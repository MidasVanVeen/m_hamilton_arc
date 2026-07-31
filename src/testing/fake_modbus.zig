const std = @import("std");
const assert = std.debug.assert;

const config = @import("../config.zig");
const m_modbus = @import("m_modbus");
const register_layout = @import("../register_layout.zig");
const types = @import("../types.zig");

const FunctionCode = std.meta.Tag(m_modbus.ProtocolDataUnit);

const max_unit_id = config.last_probe_unit_id;
const max_response_data_len: u32 = 64;

pub const FakeArcTransport = struct {
    pub const RequestOptions = struct {
        timeout_ms: u32 = 0,
    };

    pub const ResponseResult = union(enum) {
        ok: m_modbus.ModbusResponse,
        timeout,
        failed,
    };

    responding_units: [max_unit_id + 1]bool = [_]bool{false} ** (max_unit_id + 1),
    last_request: ?m_modbus.ModbusRequest = null,
    response_data: [max_response_data_len]u8 = undefined,
    request_count: u32 = 0,
    free_count: u32 = 0,

    available_channels: u32 = (@as(u32, 1) << 0) | (@as(u32, 1) << 6),
    available_physical_units: u32 = @intFromEnum(types.HamiltonArcUnit.celsius),
    operator_level: u32 = @intFromEnum(types.OperatorLevel.specialist),
    primary_value: f32 = 1.0,
    secondary_value: f32 = 2.0,

    timeout_address: ?u16 = null,
    timeout_error_unit_id: ?u8 = null,
    exception_address: ?u16 = null,
    mismatched_unit_address: ?u16 = null,
    wrong_function_address: ?u16 = null,
    fail_primary_index: ?u3 = null,
    fail_secondary_index: ?u4 = null,
    write_invalid_address: bool = false,
    write_invalid_quantity: bool = false,
    write_wrong_function: bool = false,
    force_send_error: bool = false,
    force_recv_error: bool = false,

    pub fn init(
        _: std.Io,
        _: std.mem.Allocator,
        _: *std.Io.Reader,
        _: *std.Io.Writer,
    ) !*@This() {
        unreachable;
    }

    pub fn deinit(_: *@This()) !void {}

    pub fn addRespondingUnit(transport: *@This(), unit_id: u8) void {
        config.assert_unit_id_valid(unit_id);

        transport.responding_units[unit_id] = true;
        assert(transport.responding_units[unit_id]);
    }

    pub fn send_request(
        transport: *@This(),
        request: m_modbus.ModbusRequest,
        options: RequestOptions,
    ) !void {
        return transport.sendRequest(request, options);
    }

    pub fn sendRequest(
        transport: *@This(),
        request: m_modbus.ModbusRequest,
        options: RequestOptions,
    ) !void {
        assert(options.timeout_ms <= 1_000);
        if (transport.force_send_error) return error.WriteFailed;

        transport.last_request = request;
        transport.request_count += 1;
    }

    pub fn recv_response(transport: *@This()) !ResponseResult {
        return transport.recvResponse();
    }

    pub fn recvResponse(transport: *@This()) !ResponseResult {
        if (transport.force_recv_error) return error.WriteFailed;

        const request = transport.last_request orelse return error.NoRequest;
        if (transport.timeout_error_unit_id == request.unit_id) return error.Timeout;
        if (request.unit_id <= max_unit_id) {
            if (transport.responding_units[request.unit_id]) {
                return transport.responseForRequest(request);
            }
        }

        return .timeout;
    }

    pub fn freeResponse(transport: *@This(), _: ResponseResult) void {
        transport.free_count += 1;
    }

    fn responseForRequest(
        transport: *@This(),
        request: m_modbus.ModbusRequest,
    ) ResponseResult {
        switch (request.pdu) {
            .read_holding_registers => |read_request| {
                return transport.readHoldingRegistersResponse(request.unit_id, read_request);
            },
            .write_multiple_registers => |write_request| {
                return transport.writeMultipleRegistersResponse(request.unit_id, write_request);
            },
            else => return .timeout,
        }
    }

    fn readHoldingRegistersResponse(
        transport: *@This(),
        unit_id: u8,
        request: m_modbus.ReadRegistersRequest,
    ) ResponseResult {
        if (transport.timeout_address == request.address) return .timeout;
        if (transport.exception_address == request.address) {
            return .{
                .ok = .{
                    .unit_id = unit_id,
                    .pdu = .{
                        .exception = .{
                            .function_code = .read_holding_registers,
                            .exception_code = .server_device_failure,
                        },
                    },
                },
            };
        }

        const response_unit_id = if (transport.mismatched_unit_address == request.address)
            unit_id + 1
        else
            unit_id;
        const function_code: FunctionCode = if (transport.wrong_function_address == request.address)
            .read_coils
        else
            .read_holding_registers;
        const response_len = transport.writeReadRegisterData(request);

        return transport.normalResponse(response_unit_id, function_code, response_len);
    }

    fn writeMultipleRegistersResponse(
        transport: *@This(),
        unit_id: u8,
        request: m_modbus.WriteMultipleRegistersRequest,
    ) ResponseResult {
        if (transport.timeout_address == request.address) return .timeout;

        const response_address = if (transport.write_invalid_address)
            request.address + 1
        else
            request.address;
        const response_quantity: u16 = if (transport.write_invalid_quantity)
            @intCast(request.values.len + 1)
        else
            @intCast(request.values.len);
        const function_code: FunctionCode = if (transport.write_wrong_function)
            .read_holding_registers
        else
            .write_multiple_registers;

        std.mem.writeInt(u16, transport.response_data[0..2], response_address, .big);
        std.mem.writeInt(u16, transport.response_data[2..4], response_quantity, .big);
        return transport.normalResponse(unit_id, function_code, 4);
    }

    fn writeReadRegisterData(
        transport: *@This(),
        request: m_modbus.ReadRegistersRequest,
    ) u8 {
        if (request.address == register_layout.available_channels.address) {
            return transport.writeU32RegisterResponse(transport.available_channels);
        }
        if (request.address == register_layout.operator_level.address) {
            return transport.writeU32RegisterResponse(transport.operator_level);
        }
        if (request.address == register_layout.serial_number.address) {
            return transport.writeStringRegisterResponse();
        }

        if (primaryMeasurementIndex(request.address)) |index| {
            if (transport.fail_primary_index == index) return 0;
            return transport.writePrimaryMeasurementResponse(transport.primary_value);
        }
        if (secondaryMeasurementIndex(request.address)) |index| {
            if (transport.fail_secondary_index == index) return 0;
            return transport.writeSecondaryMeasurementResponse(transport.secondary_value);
        }
        if (primaryAvailableUnitsIndex(request.address) != null) {
            return transport.writeU32RegisterResponse(transport.available_physical_units);
        }
        if (sensorStringAddress(request.address)) return transport.writeStringRegisterResponse();
        if (primaryDescriptionIndex(request.address) != null) {
            return transport.writeStringRegisterResponse();
        }
        if (secondaryDescriptionIndex(request.address) != null) {
            return transport.writeStringRegisterResponse();
        }

        return 0;
    }

    fn normalResponse(
        transport: *@This(),
        unit_id: u8,
        function_code: FunctionCode,
        response_len: u8,
    ) ResponseResult {
        assert(@as(u32, response_len) <= max_response_data_len);

        return .{
            .ok = .{
                .unit_id = unit_id,
                .pdu = .{
                    .normal = .{
                        .function_code = function_code,
                        .data = m_modbus.ResponseData.from_slice(transport.response_data[0..response_len]) catch unreachable,
                    },
                },
            },
        };
    }

    fn writeStringRegisterResponse(transport: *@This()) u8 {
        const response = [_]u8{
            16,
            'B',
            'A',
            'D',
            'C',
            'F',
            'E',
            'H',
            'G',
            'J',
            'I',
            'L',
            'K',
            'N',
            'M',
            'P',
            'O',
        };
        return transport.copyResponseData(&response);
    }

    fn writeU32RegisterResponse(transport: *@This(), value: u32) u8 {
        transport.response_data[0] = 4;
        transport.writeHamiltonU32(1, value);
        return 5;
    }

    fn writePrimaryMeasurementResponse(transport: *@This(), value: f32) u8 {
        @memset(transport.response_data[0..21], 0);
        transport.response_data[0] = 20;
        transport.writeHamiltonU32(1, @intFromEnum(types.HamiltonArcUnit.celsius));
        transport.writeHamiltonU32(5, @bitCast(value));
        transport.writeHamiltonU32(13, @bitCast(@as(f32, 0.0)));
        transport.writeHamiltonU32(17, @bitCast(@as(f32, 10.0)));
        return 21;
    }

    fn writeSecondaryMeasurementResponse(transport: *@This(), value: f32) u8 {
        @memset(transport.response_data[0..13], 0);
        transport.response_data[0] = 12;
        transport.writeHamiltonU32(1, @intFromEnum(types.HamiltonArcUnit.celsius));
        transport.writeHamiltonU32(5, @bitCast(value));
        transport.writeHamiltonU32(9, @bitCast(@as(f32, 0.5)));
        return 13;
    }

    fn writeHamiltonU32(transport: *@This(), offset: u8, value: u32) void {
        const offset_end: u32 = @as(u32, offset) + 4;
        assert(offset_end <= max_response_data_len);

        const low_word: u16 = @truncate(value);
        const high_word: u16 = @truncate(value >> 16);
        std.mem.writeInt(u16, transport.response_data[offset..][0..2], low_word, .big);
        std.mem.writeInt(u16, transport.response_data[offset + 2 ..][0..2], high_word, .big);
    }

    fn copyResponseData(transport: *@This(), data: []const u8) u8 {
        const data_len: u32 = @intCast(data.len);
        assert(data_len <= max_response_data_len);

        var index: u32 = 0;
        while (index < data_len) : (index += 1) {
            transport.response_data[index] = data[index];
        }
        return @intCast(data_len);
    }
};

fn sensorStringAddress(address: u16) bool {
    inline for (std.meta.fields(types.SensorIdentification)) |field| {
        const field_enum = @field(
            std.meta.FieldEnum(types.SensorIdentification),
            field.name,
        );
        if (address == register_layout.sensor_identification_field(field_enum).address) {
            return true;
        }
    }

    return false;
}

fn primaryDescriptionIndex(address: u16) ?u3 {
    var index: u8 = 0;
    while (index < config.primary_measurement_count) : (index += 1) {
        const channel_index: u3 = @intCast(index);
        if (address == register_layout.pmc_description(channel_index).address) return channel_index;
    }

    return null;
}

fn primaryAvailableUnitsIndex(address: u16) ?u3 {
    var index: u8 = 0;
    while (index < config.primary_measurement_count) : (index += 1) {
        const channel_index: u3 = @intCast(index);
        if (address == register_layout.pmc_available_physical_units(channel_index).address) {
            return channel_index;
        }
    }

    return null;
}

fn primaryMeasurementIndex(address: u16) ?u3 {
    var index: u8 = 0;
    while (index < config.primary_measurement_count) : (index += 1) {
        const channel_index: u3 = @intCast(index);
        if (address == register_layout.pmc_measurement(channel_index).address) {
            return channel_index;
        }
    }

    return null;
}

fn secondaryDescriptionIndex(address: u16) ?u4 {
    var index: u8 = 0;
    while (index < config.secondary_measurement_count) : (index += 1) {
        const channel_index: u4 = @intCast(index);
        if (address == register_layout.smc_description(channel_index).address) {
            return channel_index;
        }
    }

    return null;
}

fn secondaryMeasurementIndex(address: u16) ?u4 {
    var index: u8 = 0;
    while (index < config.secondary_measurement_count) : (index += 1) {
        const channel_index: u4 = @intCast(index);
        if (address == register_layout.smc_measurement(channel_index).address) {
            return channel_index;
        }
    }

    return null;
}
