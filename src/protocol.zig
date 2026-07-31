const std = @import("std");
const assert = std.debug.assert;

const config = @import("config.zig");
const m_modbus = @import("m_modbus");
const probe_mod = @import("probe.zig");
const register_layout = @import("register_layout.zig");
const types = @import("types.zig");

const parse_operator_level_response =
    @import("parsers/operator_level.zig").parse_operator_level_response;
const parse_primary_measurement_response =
    @import("parsers/primary_measurement.zig").parse_primary_measurement_response;
const parse_secondary_measurement_response =
    @import("parsers/secondary_measurement.zig").parse_secondary_measurement_response;
const parse_string_response = @import("parsers/string.zig").parse_string_response;

const ProbeData = probe_mod.ProbeData;

const ReadRegistersRequest = m_modbus.ReadRegistersRequest;

const first_probe_unit_id = config.first_probe_unit_id;
const last_probe_unit_id = config.last_probe_unit_id;
const primary_measurement_count = config.primary_measurement_count;
const secondary_measurement_count = config.secondary_measurement_count;
const request_timeout_ms = config.request_timeout_ms;

/// Returns whether one bad probe response can be skipped while work continues.
///
/// Caller:
/// - Should use this for protocol and parser errors from one probe request.
///
/// Effects:
/// - Classifies malformed probe responses and Modbus exceptions as recoverable.
/// - Classifies transport, task, allocation, and API-state failures as unrecoverable.
///
/// Failure:
/// - Does not return errors.
pub fn error_is_recoverable(err: anyerror) bool {
    return switch (err) {
        error.CrcMismatch,
        error.InvalidExceptionLength,
        error.InvalidLength,
        error.InvalidOperatorLevel,
        error.InvalidProtocolId,
        error.InvalidRegisterAlignment,
        error.InvalidWriteResponse,
        error.MismatchedUnitId,
        error.ModbusException,
        error.NotEnoughData,
        error.Timeout,
        error.TransactionIdMismatch,
        error.UnknownExceptionCode,
        error.UnknownFunctionCode,
        error.UnmatchedEnumValue,
        error.UnsupportedFunctionCode,
        => true,
        else => false,
    };
}

/// Result of advancing a probe scan by one Modbus response.
///
/// Values:
/// - `done` means the scan state has no more unit IDs to try.
/// - `skip` means this response did not identify a usable probe.
/// - `unit_id` contains a valid responding probe unit ID.
pub const ProbeScanResult = union(enum) {
    done,
    skip,
    unit_id: u8,
};

/// Computes the parsed payload type returned by a parser function.
///
/// Caller:
/// - Must pass a parser function with an explicit error-union return type.
///
/// Effects:
/// - Extracts the success payload type from the parser's return type at compile time.
///
/// Failure:
/// - Emits a compile error if `parser` is not a function.
/// - Emits a compile error if the parser has no explicit return type.
/// - Emits a compile error if the parser does not return an error union.
pub fn ParserResult(comptime parser: anytype) type {
    const parser_type = @TypeOf(parser);
    const parser_info = @typeInfo(parser_type);
    if (parser_info != .@"fn") @compileError("parser must be a function");

    const return_type = parser_info.@"fn".return_type orelse
        @compileError("parser must have an explicit return type");

    return switch (@typeInfo(return_type)) {
        .error_union => |error_union| error_union.payload,
        else => @compileError("parser must return an error union"),
    };
}

/// Builds the Hamilton ARC protocol layer for a concrete Modbus transport.
///
/// Caller:
/// - Must provide the same transport type used by the Modbus client.
///
/// Effects:
/// - Binds protocol helpers to the concrete Modbus client and response types.
/// - Provides request helpers that combine Modbus transactions with ARC parsing.
///
/// Failure:
/// - Does not return errors directly.
pub fn HamiltonArcProtocol(comptime ModbusTransport: type) type {
    const ModbusClient = m_modbus.ModbusClient(ModbusTransport);
    const ModbusResponse = m_modbus.ModbusResponse;

    return struct {
        client: *ModbusClient,

        /// Creates a protocol wrapper around an existing Modbus client.
        ///
        /// Caller:
        /// - Must pass a non-null client pointer.
        /// - Must keep the client alive for at least as long as the protocol.
        ///
        /// Effects:
        /// - Stores the client pointer without taking ownership.
        ///
        /// Failure:
        /// - Does not return errors.
        pub fn init(client: *ModbusClient) @This() {
            assert(@intFromPtr(client) != 0);

            return .{ .client = client };
        }

        /// Advances a Modbus scan state and classifies the next scan response.
        ///
        /// Caller:
        /// - Must pass a scan state compatible with the underlying Modbus client.
        /// - The scan request should target a register that identifies probe presence.
        ///
        /// Effects:
        /// - Advances the Modbus client scan state by one response.
        /// - Converts out-of-range unit IDs and failed probe responses into `.skip`.
        ///
        /// Failure:
        /// - Returns unrecoverable transport errors from advancing the scan state.
        /// - Logs recoverable scan failures, malformed responses, timeouts, or exceptions and returns `.skip`.
        pub fn next_scan_unit_id(protocol: *@This(), scan_state: anytype) !ProbeScanResult {
            const unit_id = ModbusClient.peek_next_unit_id(scan_state) orelse return .done;
            const result = protocol.client.next(scan_state) catch |err| {
                if (!error_is_recoverable(err)) return err;
                std.log.info("Failed to reach probe during scan (unit_id={}): {}", .{ unit_id, err });
                return .skip;
            } orelse return .done;

            const response = @This().unwrap_response_result(result) catch |err| {
                std.log.warn("Failed to identify probe during scan (unit_id={}): {}", .{ unit_id, err });
                return .skip;
            };

            if (response.unit_id < first_probe_unit_id) return .skip;
            if (response.unit_id > last_probe_unit_id) return .skip;

            return .{ .unit_id = response.unit_id };
        }

        /// Reads and parses the probe operator level.
        ///
        /// Caller:
        /// - Must pass a driver-supported unit ID.
        ///
        /// Effects:
        /// - Reads the operator-level register from the target probe.
        /// - Parses the response into an `OperatorLevel`.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the request.
        pub fn request_operator_level(protocol: *@This(), unit_id: u8) !types.OperatorLevel {
            return protocol.request_parsed(
                parse_operator_level_response,
                unit_id,
                register_layout.operator_level,
            );
        }

        /// Reads all sensor-identification fields from a probe.
        ///
        /// Caller:
        /// - Must pass a driver-supported unit ID.
        ///
        /// Effects:
        /// - Reads each sensor-identification register defined by `SensorIdentification`.
        /// - Parses each field as a Hamilton ARC string.
        /// - Returns a fully populated sensor-identification struct.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the first failed field request.
        pub fn request_sensor_identification(
            protocol: *@This(),
            unit_id: u8,
        ) !types.SensorIdentification {
            config.assert_unit_id_valid(unit_id);

            var sensor_identification: types.SensorIdentification = undefined;
            inline for (std.meta.fields(types.SensorIdentification)) |field| {
                const field_enum = @field(
                    std.meta.FieldEnum(types.SensorIdentification),
                    field.name,
                );
                @field(sensor_identification, field.name) = try protocol.request_parsed(
                    parse_string_response,
                    unit_id,
                    register_layout.sensor_identification_field(field_enum),
                );
            }

            return sensor_identification;
        }

        /// Writes a new operator level to the target probe.
        ///
        /// Caller:
        /// - Must pass a driver-supported unit ID.
        /// - Must pass an operator level with a valid Hamilton ARC password mapping.
        ///
        /// Effects:
        /// - Encodes the operator-level value and password into four Modbus registers.
        /// - Sends a write-multiple-registers request to the operator-level register.
        ///
        /// Failure:
        /// - Returns Modbus transport, exception, or malformed write-response errors.
        pub fn write_operator_level(
            protocol: *@This(),
            unit_id: u8,
            operator_level: types.OperatorLevel,
        ) !void {
            config.assert_unit_id_valid(unit_id);

            const code: u32 = @intFromEnum(operator_level);
            const password = operator_level.password();
            const registers = [_]u16{
                @truncate(code),
                @truncate(code >> 16),
                @truncate(password),
                @truncate(password >> 16),
            };

            const request: m_modbus.ModbusRequest = .{
                .unit_id = unit_id,
                .pdu = .{
                    .write_multiple_registers = .{
                        .address = register_layout.operator_level.address,
                        .values = &registers,
                    },
                },
            };

            const result = try protocol.client.transact(
                request,
                .{ .timeout_ms = request_timeout_ms },
            );

            const response = try @This().unwrap_response_result(result);
            if (response.unit_id != unit_id) return error.MismatchedUnitId;

            switch (response.pdu.normal.function_code) {
                .write_multiple_registers => {},
                else => return error.UnknownFunctionCode,
            }

            const data = response.pdu.normal.data.slice();
            if (data.len != 4) return error.InvalidLength;

            const address = std.mem.readInt(u16, data[0..2], .big);
            const quantity = std.mem.readInt(u16, data[2..4], .big);
            if (address != register_layout.operator_level.address) return error.InvalidWriteResponse;
            if (quantity != registers.len) return error.InvalidWriteResponse;
        }

        /// Reads all currently advertised primary measurements into probe data.
        ///
        /// Caller:
        /// - Must pass probe data with a valid unit ID and populated available-channel data.
        ///
        /// Effects:
        /// - Reads each advertised primary measurement register.
        /// - Parses each response into a `PrimaryMeasurement`.
        /// - Stages each measurement outside the probe data while requests are in flight.
        /// - Stores measurements only after every advertised primary read succeeds.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the first failed request.
        pub fn request_all_primary_measurements(protocol: *@This(), probe: *ProbeData) !void {
            config.assert_unit_id_valid(probe.unit_id);

            var indices: [primary_measurement_count]u3 = undefined;
            const count = probe.available_channels.pmc_array_of_indices(&indices);

            var measurements: [primary_measurement_count]types.PrimaryMeasurement = undefined;
            for (indices[0..count]) |index| {
                measurements[index] = try protocol.request_parsed(
                    parse_primary_measurement_response,
                    probe.unit_id,
                    register_layout.pmc_measurement(index),
                );
            }
            for (indices[0..count]) |index| {
                probe.pmc_measurements[index] = measurements[index];
            }
        }

        /// Reads all currently advertised secondary measurements into probe data.
        ///
        /// Caller:
        /// - Must pass probe data with a valid unit ID and populated available-channel data.
        ///
        /// Effects:
        /// - Reads each advertised secondary measurement register.
        /// - Parses each response into a `SecondaryMeasurement`.
        /// - Stages each measurement outside the probe data while requests are in flight.
        /// - Stores measurements only after every advertised secondary read succeeds.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the first failed request.
        pub fn request_all_secondary_measurements(protocol: *@This(), probe: *ProbeData) !void {
            config.assert_unit_id_valid(probe.unit_id);

            var indices: [secondary_measurement_count]u4 = undefined;
            const count = probe.available_channels.smc_array_of_indices(&indices);

            var measurements: [secondary_measurement_count]types.SecondaryMeasurement = undefined;
            for (indices[0..count]) |index| {
                measurements[index] = try protocol.request_parsed(
                    parse_secondary_measurement_response,
                    probe.unit_id,
                    register_layout.smc_measurement(index),
                );
            }
            for (indices[0..count]) |index| {
                probe.smc_measurements[index] = measurements[index];
            }
        }

        /// Reads holding registers and parses the normal response payload.
        ///
        /// Caller:
        /// - Must pass a driver-supported unit ID.
        /// - Must pass a parser compatible with the requested register layout.
        ///
        /// Effects:
        /// - Sends one read-holding-registers request with the default request timeout.
        /// - Verifies that the response unit ID matches the requested unit ID.
        /// - Verifies that the response function code matches read-holding-registers.
        /// - Parses the normal response payload with the provided parser.
        ///
        /// Failure:
        /// - Returns Modbus transport errors, protocol response errors, mismatched unit IDs,
        ///   unexpected function codes, or parser errors.
        pub fn request_parsed(
            protocol: *@This(),
            comptime parser: anytype,
            unit_id: u8,
            request: ReadRegistersRequest,
        ) !ParserResult(parser) {
            config.assert_unit_id_valid(unit_id);

            const result = try protocol.client.transact(
                .{ .unit_id = unit_id, .pdu = .{ .read_holding_registers = request } },
                .{ .timeout_ms = request_timeout_ms },
            );

            const response = try @This().unwrap_response_result(result);
            if (response.unit_id != unit_id) return error.MismatchedUnitId;
            switch (response.pdu.normal.function_code) {
                .read_holding_registers => {},
                else => return error.UnknownFunctionCode,
            }

            return try parser(response.pdu.normal.data.slice());
        }

        /// Converts a Modbus response result into a normal Modbus response.
        ///
        /// Caller:
        /// - Must pass a response result returned by the same transport used by this protocol.
        ///
        /// Effects:
        /// - Accepts only successful normal Modbus responses.
        /// - Converts Modbus exception responses into `error.ModbusException`.
        /// - Converts non-success response results into `error.Timeout`.
        ///
        /// Failure:
        /// - Returns `error.ModbusException` for Modbus exception PDUs.
        /// - Returns `error.Timeout` for all non-success response results.
        fn unwrap_response_result(result: ModbusTransport.ResponseResult) !ModbusResponse {
            switch (result) {
                .ok => |response| switch (response.pdu) {
                    .normal => return response,
                    .exception => return error.ModbusException,
                },
                else => return error.Timeout,
            }
        }
    };
}

test "error recoverability classifies malformed responses separately from transport failures" {
    try std.testing.expect(error_is_recoverable(error.InvalidLength));
    try std.testing.expect(error_is_recoverable(error.InvalidWriteResponse));
    try std.testing.expect(error_is_recoverable(error.ModbusException));
    try std.testing.expect(!error_is_recoverable(error.WriteFailed));
    try std.testing.expect(!error_is_recoverable(error.OutOfMemory));
}

test "request parsed validates response shape before parsing" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Protocol = HamiltonArcProtocol(FakeTransport);

    var transport: FakeTransport = .{};
    transport.addRespondingUnit(1);

    var client: Client = .{ .transport = transport };
    var protocol: Protocol = .init(&client);

    const operator_level = try protocol.request_operator_level(1);
    try std.testing.expectEqual(types.OperatorLevel.specialist, operator_level);

    client.transport.mismatched_unit_address = register_layout.operator_level.address;
    try std.testing.expectError(error.MismatchedUnitId, protocol.request_operator_level(1));
    client.transport.mismatched_unit_address = null;

    client.transport.wrong_function_address = register_layout.operator_level.address;
    try std.testing.expectError(error.UnknownFunctionCode, protocol.request_operator_level(1));
    client.transport.wrong_function_address = null;

    client.transport.exception_address = register_layout.operator_level.address;
    try std.testing.expectError(error.ModbusException, protocol.request_operator_level(1));
    client.transport.exception_address = null;

    client.transport.timeout_address = register_layout.operator_level.address;
    try std.testing.expectError(error.Timeout, protocol.request_operator_level(1));
}

test "write operator level validates write response" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Protocol = HamiltonArcProtocol(FakeTransport);

    var transport: FakeTransport = .{};
    transport.addRespondingUnit(1);

    var client: Client = .{ .transport = transport };
    var protocol: Protocol = .init(&client);

    try protocol.write_operator_level(1, .specialist);

    client.transport.write_invalid_address = true;
    try std.testing.expectError(
        error.InvalidWriteResponse,
        protocol.write_operator_level(1, .specialist),
    );
    client.transport.write_invalid_address = false;

    client.transport.write_invalid_quantity = true;
    try std.testing.expectError(
        error.InvalidWriteResponse,
        protocol.write_operator_level(1, .specialist),
    );
    client.transport.write_invalid_quantity = false;

    client.transport.write_wrong_function = true;
    try std.testing.expectError(
        error.UnknownFunctionCode,
        protocol.write_operator_level(1, .specialist),
    );
}

test "primary measurement refresh stages reads before mutating probe" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Protocol = HamiltonArcProtocol(FakeTransport);

    var transport: FakeTransport = .{
        .available_channels = (@as(u32, 1) << 0) | (@as(u32, 1) << 1),
        .primary_value = 99.0,
        .fail_primary_index = 1,
    };
    transport.addRespondingUnit(1);

    var client: Client = .{ .transport = transport };
    var protocol: Protocol = .init(&client);
    var probe: ProbeData = undefined;
    probe.unit_id = 1;
    probe.available_channels = .{ .value = transport.available_channels };
    probe.pmc_measurements[0] = .{
        .value = 1.0,
        .unit = .celsius,
        .range = .{ .min = 0.0, .max = 10.0 },
    };
    probe.pmc_measurements[1] = .{
        .value = 2.0,
        .unit = .celsius,
        .range = .{ .min = 0.0, .max = 10.0 },
    };

    try std.testing.expectError(error.NotEnoughData, protocol.request_all_primary_measurements(&probe));
    try std.testing.expectEqual(@as(f32, 1.0), probe.pmc_measurements[0].value);
    try std.testing.expectEqual(@as(f32, 2.0), probe.pmc_measurements[1].value);
}

test "secondary measurement refresh stages reads before mutating probe" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Protocol = HamiltonArcProtocol(FakeTransport);

    var transport: FakeTransport = .{
        .available_channels = (@as(u32, 1) << 6) | (@as(u32, 1) << 7),
        .secondary_value = 88.0,
        .fail_secondary_index = 1,
    };
    transport.addRespondingUnit(1);

    var client: Client = .{ .transport = transport };
    var protocol: Protocol = .init(&client);
    var probe: ProbeData = undefined;
    probe.unit_id = 1;
    probe.available_channels = .{ .value = transport.available_channels };
    probe.smc_measurements[0] = .{
        .value = 3.0,
        .unit = .celsius,
        .standard_deviation = 0.1,
    };
    probe.smc_measurements[1] = .{
        .value = 4.0,
        .unit = .celsius,
        .standard_deviation = 0.2,
    };

    try std.testing.expectError(error.NotEnoughData, protocol.request_all_secondary_measurements(&probe));
    try std.testing.expectEqual(@as(f32, 3.0), probe.smc_measurements[0].value);
    try std.testing.expectEqual(@as(f32, 4.0), probe.smc_measurements[1].value);
}
