const std = @import("std");
const assert = std.debug.assert;

const config = @import("config.zig");
const m_modbus = @import("m_modbus");
const probe_mod = @import("probe.zig");
const probe_store = @import("probe_store.zig");
const protocol_mod = @import("protocol.zig");
const register_layout = @import("register_layout.zig");
const types = @import("types.zig");

const parse_available_channels_response =
    @import("parsers/available_channels.zig").parse_available_channels_response;
const parse_available_physical_units_response =
    @import("parsers/available_physical_units.zig").parse_available_physical_units_response;
const parse_string_response = @import("parsers/string.zig").parse_string_response;

const ProbeData = probe_mod.ProbeData;
const HamiltonArcProbeStore = probe_store.HamiltonArcProbeStore;

const first_probe_unit_id = config.first_probe_unit_id;
const last_probe_unit_id = config.last_probe_unit_id;
const max_probe_count = config.max_probe_count;
const primary_measurement_count = config.primary_measurement_count;
const secondary_measurement_count = config.secondary_measurement_count;
const scan_timeout_ms = config.scan_timeout_ms;

/// Configures the inclusive unit-id range used for probe scans.
///
/// Fields:
/// - `first_unit_id` is the first unit ID included in the scan.
/// - `last_unit_id` is the last unit ID included in the scan.
///
/// Notes:
/// - Defaults to the full Hamilton ARC probe range.
/// - Public validation rejects ranges outside the driver-supported unit IDs.
pub const ProbeScanOptions = struct {
    first_unit_id: u8 = first_probe_unit_id,
    last_unit_id: u8 = last_probe_unit_id,

    /// Validates a caller-provided probe scan range.
    ///
    /// Caller:
    /// - Should call when scan bounds may come from runtime configuration or user code.
    ///
    /// Effects:
    /// - Requires the first unit ID to be within the driver-supported range.
    /// - Requires the last unit ID to be within the driver-supported range.
    /// - Requires the first unit ID to be less than or equal to the last unit ID.
    ///
    /// Failure:
    /// - Returns `error.InvalidProbeScanRange` for invalid runtime input.
    pub fn validate(options: ProbeScanOptions) error{InvalidProbeScanRange}!void {
        if (options.first_unit_id < first_probe_unit_id) return error.InvalidProbeScanRange;
        if (options.last_unit_id > last_probe_unit_id) return error.InvalidProbeScanRange;
        if (options.first_unit_id > options.last_unit_id) return error.InvalidProbeScanRange;
        options.assert_valid();
    }

    /// Asserts that a probe scan range is internally consistent.
    ///
    /// Caller:
    /// - Must only use this for debug-time contract checks after input has been validated.
    ///
    /// Effects:
    /// - Requires the configured scan range to stay within driver-supported unit IDs.
    /// - Requires the first unit ID to be less than or equal to the last unit ID.
    ///
    /// Failure:
    /// - Triggers an assertion failure when a scan-range invariant is violated.
    pub fn assert_valid(options: ProbeScanOptions) void {
        assert(options.first_unit_id >= first_probe_unit_id);
        assert(options.last_unit_id <= last_probe_unit_id);
        assert(options.first_unit_id <= options.last_unit_id);
    }
};

/// Internal request for scanning absent probes in a bounded unit-id range.
///
/// Fields:
/// - `first_unit_id` and `last_unit_id` define the inclusive scan bounds.
/// - `max_found` limits how many new probes may be discovered by this request.
///
/// Notes:
/// - A zero `max_found` means the scanner should return without scanning.
/// - This type is internal to scanner and manager coordination.
pub const MissingProbeScanOptions = struct {
    first_unit_id: u8 = first_probe_unit_id,
    last_unit_id: u8 = last_probe_unit_id,
    max_found: u8 = max_probe_count,

    /// Validates a bounded missing-probe scan request.
    ///
    /// Caller:
    /// - Should call before scanner code builds candidate unit IDs from the range.
    ///
    /// Effects:
    /// - Requires the first and last unit IDs to stay within driver-supported bounds.
    /// - Requires the first unit ID to be less than or equal to the last unit ID.
    /// - Allows `max_found` to be zero so callers can intentionally skip scanning.
    ///
    /// Failure:
    /// - Returns `error.InvalidProbeScanRange` for invalid scan bounds.
    fn validate(options: MissingProbeScanOptions) error{InvalidProbeScanRange}!void {
        if (options.first_unit_id < first_probe_unit_id) return error.InvalidProbeScanRange;
        if (options.last_unit_id > last_probe_unit_id) return error.InvalidProbeScanRange;
        if (options.first_unit_id > options.last_unit_id) return error.InvalidProbeScanRange;
        options.assert_valid();
    }

    /// Asserts that a missing-probe scan request is internally consistent.
    ///
    /// Caller:
    /// - Must only use this for debug-time contract checks after input has been validated.
    ///
    /// Effects:
    /// - Requires the scan range to stay within driver-supported unit IDs.
    /// - Requires the first unit ID to be less than or equal to the last unit ID.
    /// - Requires `max_found` to fit in the maximum probe count.
    ///
    /// Failure:
    /// - Triggers an assertion failure when a missing-scan invariant is violated.
    fn assert_valid(options: MissingProbeScanOptions) void {
        assert(options.first_unit_id >= first_probe_unit_id);
        assert(options.last_unit_id <= last_probe_unit_id);
        assert(options.first_unit_id <= options.last_unit_id);
        assert(options.max_found <= max_probe_count);
    }
};

/// Builds the probe scanner layer for a concrete Modbus transport.
///
/// Caller:
/// - Must provide the same transport type used by the Modbus client.
///
/// Effects:
/// - Binds scanner logic to the concrete Modbus client and protocol types.
/// - Provides full-range, detected-probe, and missing-probe scan operations.
///
/// Failure:
/// - Does not return errors directly.
pub fn HamiltonArcProbeScanner(comptime ModbusTransport: type) type {
    const ModbusClient = m_modbus.ModbusClient(ModbusTransport);
    const HamiltonArcProtocol = protocol_mod.HamiltonArcProtocol(ModbusTransport);

    return struct {
        protocol: HamiltonArcProtocol,

        /// Creates a scanner around an existing Modbus client.
        ///
        /// Caller:
        /// - Must pass a non-null client pointer.
        /// - Must keep the client alive for at least as long as the scanner.
        ///
        /// Effects:
        /// - Initializes the protocol layer using the provided client.
        ///
        /// Failure:
        /// - Does not return errors.
        pub fn init(client: *ModbusClient) @This() {
            assert(@intFromPtr(client) != 0);

            return .{ .protocol = .init(client) };
        }

        /// Clears the probe store and scans the configured unit-id range from scratch.
        ///
        /// Caller:
        /// - Must pass a valid probe scan range.
        /// - Must serialize access to the probe store externally.
        ///
        /// Effects:
        /// - Clears all currently stored probes before scanning.
        /// - Performs a range scan over `options.first_unit_id...options.last_unit_id`.
        /// - Stores each discovered probe in the probe store.
        ///
        /// Failure:
        /// - Returns validation errors for invalid scan bounds.
        /// - Returns scan transport errors from the Modbus client.
        pub fn rescan_all(
            scanner: *@This(),
            store: *HamiltonArcProbeStore,
            options: ProbeScanOptions,
        ) !void {
            try options.validate();
            store.clear();

            const max_found = options.last_unit_id - options.first_unit_id + 1;
            assert(max_found <= max_probe_count);

            var range_scan: ModbusClient.ModbusScanStateRanged = .{
                .range = .{ .start = options.first_unit_id, .end = options.last_unit_id + 1 },
                .index = options.first_unit_id,
                .request_pdu = .{ .read_holding_registers = register_layout.serial_number },
                .request_options = .{ .timeout_ms = scan_timeout_ms },
            };

            _ = try scanner.scan_and_append(store, &range_scan, max_found);
        }

        /// Re-reads only probes that are currently marked present in the probe store.
        ///
        /// Caller:
        /// - Must serialize access to the probe store externally.
        /// - Intended for manager rediscovery after repeated measurement failures.
        ///
        /// Effects:
        /// - Copies the currently detected unit IDs.
        /// - Clears the probe store.
        /// - Attempts to rediscover only those copied unit IDs.
        /// - Stores probes that still respond successfully.
        ///
        /// Failure:
        /// - Returns scan transport errors from the Modbus client.
        /// - Individual probe discovery failures are logged and skipped.
        pub fn rescan_detected(
            scanner: *@This(),
            store: *HamiltonArcProbeStore,
        ) !u8 {
            var unit_ids: [max_probe_count]u8 = undefined;
            const unit_id_count = store.detected_unit_ids(&unit_ids);

            store.clear();
            if (unit_id_count == 0) return 0;
            return try scanner.scan_probe_unit_ids(
                store,
                unit_ids[0..unit_id_count],
                unit_id_count,
            );
        }

        /// Scans absent unit IDs in a bounded range without clearing present probes.
        ///
        /// Caller:
        /// - Must pass a validated missing-probe scan request.
        /// - Must serialize access to the probe store externally.
        ///
        /// Effects:
        /// - Returns immediately when `options.max_found` is zero.
        /// - Builds candidate unit IDs that are in range and not already present.
        /// - Scans until the candidate list is exhausted or `options.max_found` probes are found.
        /// - Stores each discovered probe while preserving existing probe entries.
        ///
        /// Failure:
        /// - Returns validation errors for invalid scan bounds.
        /// - Returns scan transport errors from the Modbus client.
        /// - Individual probe discovery failures are logged and skipped.
        pub fn scan_missing(
            scanner: *@This(),
            store: *HamiltonArcProbeStore,
            options: MissingProbeScanOptions,
        ) !u8 {
            if (options.max_found == 0) return 0;
            try options.validate();

            var candidate_unit_ids: [max_probe_count]u8 = undefined;
            var candidate_unit_id_count: u8 = 0;

            var unit_id = options.first_unit_id;
            while (unit_id <= options.last_unit_id) : (unit_id += 1) {
                if (!store.has_unit_id(unit_id)) {
                    candidate_unit_ids[candidate_unit_id_count] = unit_id;
                    candidate_unit_id_count += 1;
                }
            }

            return try scanner.scan_probe_unit_ids(
                store,
                candidate_unit_ids[0..candidate_unit_id_count],
                options.max_found,
            );
        }

        /// Scans a fixed slice of unit IDs and appends newly discovered probes to the store.
        ///
        /// Caller:
        /// - Must pass no more than the maximum probe count of unit IDs.
        /// - Must serialize access to the probe store externally.
        /// - `max_found` must fit in the maximum probe count.
        ///
        /// Effects:
        /// - Creates a sliced Modbus scan over the provided unit IDs.
        /// - Reads the serial-number register to detect responding probes.
        /// - Delegates probe loading and storage to `scan_and_append`.
        ///
        /// Failure:
        /// - Returns scan transport errors from the Modbus client.
        /// - Probe read failures are handled by `scan_and_append`.
        fn scan_probe_unit_ids(
            scanner: *@This(),
            store: *HamiltonArcProbeStore,
            unit_ids: []const u8,
            max_found: u8,
        ) !u8 {
            assert(unit_ids.len <= max_probe_count);
            assert(max_found <= max_probe_count);

            var slice_scan: ModbusClient.ModbusScanStateSliced = .{
                .slice = unit_ids,
                .index = 0,
                .request_pdu = .{ .read_holding_registers = register_layout.serial_number },
                .request_options = .{ .timeout_ms = scan_timeout_ms },
            };

            return try scanner.scan_and_append(store, &slice_scan, max_found);
        }

        /// Drives a Modbus scan state and appends newly discovered probes to the store.
        ///
        /// Caller:
        /// - Must pass a scan state configured for reading the probe serial-number register.
        /// - Must serialize access to the probe store externally.
        /// - `max_found` must fit in the maximum probe count.
        ///
        /// Effects:
        /// - Advances the provided scan state until it is done or enough probes are found.
        /// - Skips unit IDs that are already present in the probe store.
        /// - Reads full probe data before storing a newly discovered probe.
        ///
        /// Failure:
        /// - Returns scan transport errors from the Modbus client.
        /// - Logs and skips unit IDs whose probe data cannot be read.
        fn scan_and_append(
            scanner: *@This(),
            store: *HamiltonArcProbeStore,
            scan_state: anytype,
            max_found: u8,
        ) !u8 {
            assert(max_found <= max_probe_count);

            var found: u8 = 0;
            var iterations: u8 = 0;
            scan: while (true) {
                const scan_result = try scanner.protocol.next_scan_unit_id(scan_state);

                switch (scan_result) {
                    .done => break :scan,
                    .skip => {
                        assert(iterations < max_probe_count);
                        iterations += 1;
                    },
                    .unit_id => |unit_id| {
                        assert(iterations < max_probe_count);
                        iterations += 1;

                        if (store.has_unit_id(unit_id)) continue;

                        const probe = scanner.read_probe_data(unit_id) catch |err| {
                            if (!protocol_mod.error_is_recoverable(err)) return err;
                            std.log.warn("Failed to discover probe {d}: {}", .{ unit_id, err });
                            continue;
                        };

                        store.store_probe_data(unit_id, probe);
                        found += 1;
                        if (found == max_found) break :scan;
                    },
                }
            }

            return found;
        }

        /// Reads all metadata and current measurements needed to initialize one probe.
        ///
        /// Caller:
        /// - Must pass a driver-supported unit ID.
        /// - Should call only after the unit ID has responded during scanning.
        ///
        /// Effects:
        /// - Reads sensor identification and available channels.
        /// - Raises the probe to specialist operator level when needed.
        /// - Reads primary and secondary metadata for available channels.
        /// - Reads initial primary and secondary measurements.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from any required request.
        fn read_probe_data(scanner: *@This(), unit_id: u8) !ProbeData {
            config.assert_unit_id_valid(unit_id);

            var probe: ProbeData = undefined;
            probe.unit_id = unit_id;
            probe.sensor_identification =
                try scanner.protocol.request_sensor_identification(unit_id);
            probe.available_channels = try scanner.protocol.request_parsed(
                parse_available_channels_response,
                unit_id,
                register_layout.available_channels,
            );

            const operator_level = try scanner.protocol.request_operator_level(unit_id);
            if (operator_level != .specialist) {
                try scanner.protocol.write_operator_level(unit_id, .specialist);
            }

            try scanner.read_primary_metadata(&probe);
            try scanner.read_secondary_metadata(&probe);
            try scanner.protocol.request_all_primary_measurements(&probe);
            try scanner.protocol.request_all_secondary_measurements(&probe);
            return probe;
        }

        /// Reads primary-channel metadata for the probe's advertised primary channels.
        ///
        /// Caller:
        /// - Must pass probe data with a valid unit ID and populated available-channel data.
        ///
        /// Effects:
        /// - Reads descriptions for each available primary channel.
        /// - Reads available physical units for each available primary channel.
        /// - Stores metadata at the primary-channel index advertised by the probe.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the first failed request.
        fn read_primary_metadata(scanner: *@This(), probe: *ProbeData) !void {
            var indices: [primary_measurement_count]u3 = undefined;
            const count = probe.available_channels.pmc_array_of_indices(&indices);

            for (indices[0..count]) |index| {
                probe.pmc_descriptions[index] = try scanner.protocol.request_parsed(
                    parse_string_response,
                    probe.unit_id,
                    register_layout.pmc_description(index),
                );
                probe.pmc_available_units[index] = try scanner.protocol.request_parsed(
                    parse_available_physical_units_response,
                    probe.unit_id,
                    register_layout.pmc_available_physical_units(index),
                );
            }
        }

        /// Reads secondary-channel metadata for the probe's advertised secondary channels.
        ///
        /// Caller:
        /// - Must pass probe data with a valid unit ID and populated available-channel data.
        ///
        /// Effects:
        /// - Reads descriptions for each available secondary channel.
        /// - Stores metadata at the secondary-channel index advertised by the probe.
        ///
        /// Failure:
        /// - Returns Modbus, parser, or protocol errors from the first failed request.
        fn read_secondary_metadata(scanner: *@This(), probe: *ProbeData) !void {
            var indices: [secondary_measurement_count]u4 = undefined;
            const count = probe.available_channels.smc_array_of_indices(&indices);

            for (indices[0..count]) |index| {
                probe.smc_descriptions[index] = try scanner.protocol.request_parsed(
                    parse_string_response,
                    probe.unit_id,
                    register_layout.smc_description(index),
                );
            }
        }
    };
}

test "probe scan options validates supported inclusive range" {
    try (ProbeScanOptions{
        .first_unit_id = first_probe_unit_id,
        .last_unit_id = last_probe_unit_id,
    }).validate();

    try std.testing.expectError(error.InvalidProbeScanRange, (ProbeScanOptions{
        .first_unit_id = first_probe_unit_id - 1,
        .last_unit_id = last_probe_unit_id,
    }).validate());
    try std.testing.expectError(error.InvalidProbeScanRange, (ProbeScanOptions{
        .first_unit_id = first_probe_unit_id,
        .last_unit_id = last_probe_unit_id + 1,
    }).validate());
    try std.testing.expectError(error.InvalidProbeScanRange, (ProbeScanOptions{
        .first_unit_id = 5,
        .last_unit_id = 4,
    }).validate());
}

test "missing probe scan options validates supported inclusive range and max found" {
    try (MissingProbeScanOptions{
        .first_unit_id = first_probe_unit_id,
        .last_unit_id = last_probe_unit_id,
        .max_found = max_probe_count,
    }).validate();

    try (MissingProbeScanOptions{
        .first_unit_id = first_probe_unit_id,
        .last_unit_id = last_probe_unit_id,
        .max_found = 0,
    }).validate();

    try std.testing.expectError(error.InvalidProbeScanRange, (MissingProbeScanOptions{
        .first_unit_id = last_probe_unit_id,
        .last_unit_id = first_probe_unit_id,
    }).validate());
    try std.testing.expectError(error.InvalidProbeScanRange, (MissingProbeScanOptions{
        .first_unit_id = first_probe_unit_id - 1,
        .last_unit_id = last_probe_unit_id,
    }).validate());
    try std.testing.expectError(error.InvalidProbeScanRange, (MissingProbeScanOptions{
        .first_unit_id = first_probe_unit_id,
        .last_unit_id = last_probe_unit_id + 1,
    }).validate());
}

test "scanner full rescan discovers responding probes in configured range" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Scanner = HamiltonArcProbeScanner(FakeTransport);

    var transport: FakeTransport = .{
        .operator_level = @intFromEnum(types.OperatorLevel.user),
    };
    transport.addRespondingUnit(1);

    var client: Client = .{ .transport = transport };
    var scanner: Scanner = .init(&client);
    var store: HamiltonArcProbeStore = .init();

    try scanner.rescan_all(&store, .{ .first_unit_id = 1, .last_unit_id = 2 });

    try std.testing.expect(store.has_unit_id(1));
    try std.testing.expect(!store.has_unit_id(2));
    try std.testing.expectEqual(@as(u8, 1), store.probe_from_unit_id(1).?.unit_id);
    try std.testing.expect(client.transport.request_count > 1);
}

test "scanner missing scan preserves present probes and scans absent unit ids" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Scanner = HamiltonArcProbeScanner(FakeTransport);

    var transport: FakeTransport = .{};
    transport.addRespondingUnit(1);
    transport.addRespondingUnit(2);

    var client: Client = .{ .transport = transport };
    var scanner: Scanner = .init(&client);
    var store: HamiltonArcProbeStore = .init();
    var existing_probe: ProbeData = undefined;
    existing_probe.unit_id = 1;
    store.store_probe_data(1, existing_probe);

    const found = try scanner.scan_missing(&store, .{
        .first_unit_id = 1,
        .last_unit_id = 2,
        .max_found = 1,
    });

    try std.testing.expectEqual(@as(u8, 1), found);
    try std.testing.expect(store.has_unit_id(1));
    try std.testing.expect(store.has_unit_id(2));
}

test "scanner missing scan skips recoverable scan errors and continues" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Scanner = HamiltonArcProbeScanner(FakeTransport);

    var transport: FakeTransport = .{
        .timeout_error_unit_id = 1,
    };
    transport.addRespondingUnit(2);

    var client: Client = .{ .transport = transport };
    var scanner: Scanner = .init(&client);
    var store: HamiltonArcProbeStore = .init();

    const found = try scanner.scan_missing(&store, .{
        .first_unit_id = 1,
        .last_unit_id = 2,
        .max_found = 1,
    });

    try std.testing.expectEqual(@as(u8, 1), found);
    try std.testing.expect(!store.has_unit_id(1));
    try std.testing.expect(store.has_unit_id(2));
}

test "scanner detected rescan keeps only rediscovered probes" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Scanner = HamiltonArcProbeScanner(FakeTransport);

    var transport: FakeTransport = .{};
    transport.addRespondingUnit(2);

    var client: Client = .{ .transport = transport };
    var scanner: Scanner = .init(&client);
    var store: HamiltonArcProbeStore = .init();
    var probe_one: ProbeData = undefined;
    probe_one.unit_id = 1;
    var probe_two: ProbeData = undefined;
    probe_two.unit_id = 2;
    store.store_probe_data(1, probe_one);
    store.store_probe_data(2, probe_two);

    const found = try scanner.rescan_detected(&store);

    try std.testing.expectEqual(@as(u8, 1), found);
    try std.testing.expect(!store.has_unit_id(1));
    try std.testing.expect(store.has_unit_id(2));
}

test "scanner skips recoverable probe data failures but returns transport failures" {
    const fake_modbus = @import("testing/fake_modbus.zig");
    const FakeTransport = fake_modbus.FakeArcTransport;
    const Client = m_modbus.ModbusClient(FakeTransport);
    const Scanner = HamiltonArcProbeScanner(FakeTransport);

    var recoverable_transport: FakeTransport = .{
        .timeout_address = register_layout.available_channels.address,
    };
    recoverable_transport.addRespondingUnit(1);

    var recoverable_client: Client = .{ .transport = recoverable_transport };
    var recoverable_scanner: Scanner = .init(&recoverable_client);
    var store: HamiltonArcProbeStore = .init();

    try recoverable_scanner.rescan_all(&store, .{ .first_unit_id = 1, .last_unit_id = 1 });
    try std.testing.expect(!store.has_unit_id(1));

    var failing_transport: FakeTransport = .{ .force_send_error = true };
    failing_transport.addRespondingUnit(1);

    var failing_client: Client = .{ .transport = failing_transport };
    var failing_scanner: Scanner = .init(&failing_client);

    try std.testing.expectError(
        error.WriteFailed,
        failing_scanner.rescan_all(&store, .{ .first_unit_id = 1, .last_unit_id = 1 }),
    );
}
