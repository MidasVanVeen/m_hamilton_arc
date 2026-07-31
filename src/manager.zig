const std = @import("std");

const scanner = @import("scanner.zig");

/// Options shared by every manager strategy.
///
/// Fields:
/// - `probe_scan_range` limits discovery to a caller-approved unit-id range.
///
/// Notes:
/// - Strategy-specific timing and recovery options belong to the selected strategy.
pub const ManagerOptions = struct {
    probe_scan_range: scanner.ProbeScanOptions = .{},

    /// Validates manager options supplied at runtime.
    ///
    /// Caller:
    /// - Should call before starting a manager with caller-provided options.
    ///
    /// Effects:
    /// - Validates the configured probe scan range.
    ///
    /// Failure:
    /// - Returns `error.InvalidProbeScanRange` when the range is invalid.
    pub fn validate(options: ManagerOptions) error{InvalidProbeScanRange}!void {
        try options.probe_scan_range.validate();
        options.assert_valid();
    }

    /// Asserts that manager options satisfy internal invariants.
    ///
    /// Caller:
    /// - Must only call after options have been validated or constructed internally.
    ///
    /// Effects:
    /// - Asserts that the probe scan range is valid.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the range is invalid.
    pub fn assert_valid(options: ManagerOptions) void {
        options.probe_scan_range.assert_valid();
    }
};

/// Verifies the manager API produced by a strategy.
///
/// Caller:
/// - Must pass a transport type accepted by the strategy.
/// - Must pass a comptime strategy function that returns a manager structure.
///
/// Effects:
/// - Instantiates the strategy's manager type at comptime.
/// - Verifies that the manager exposes strategy options and the required public operations.
///
/// Failure:
/// - Emits a compile error when the strategy does not produce the required structure.
pub fn assertManagerStrategy(comptime ModbusTransport: type, comptime Strategy: anytype) void {
    const Manager = Strategy(ModbusTransport);
    if (@typeInfo(Manager) != .@"struct") {
        @compileError("manager strategy must produce a struct");
    }

    inline for (.{
        "StrategyOptions",
        "init",
        "start",
        "manage",
        "lock_probe_store",
        "wait_for_probe_store_change",
    }) |name| {
        if (!@hasDecl(Manager, name)) {
            @compileError("manager strategy must provide " ++ name);
        }
    }
}

/// Selects and validates a complete manager strategy for a transport.
///
/// Notes:
/// - Different strategies may return structures with different private state.
/// - The returned structure must expose a `StrategyOptions` type.
/// - All returned structures provide the common manager API checked by `assertManagerStrategy`.
///
/// Caller:
/// - Must pass a transport type accepted by both the Modbus client and strategy.
/// - Must pass a comptime strategy function that returns a manager structure.
///
/// Effects:
/// - Validates the strategy's manager API at comptime.
/// - Returns the concrete manager structure type produced for `ModbusTransport`.
///
/// Example:
/// ```zig
/// const m_hamilton_arc = @import("m_hamilton_arc");
///
/// const Transport = m_hamilton_arc.m_modbus.TimedModbusRTU(2_000, 30);
/// const Client = m_hamilton_arc.m_modbus.ModbusClient(Transport);
/// const Manager = m_hamilton_arc.HamiltonArcManager(
///     Transport,
///     m_hamilton_arc.SimpleManagerStrategy,
/// );
///
/// var client: Client = undefined;
/// try client.init(io, reader, writer);
/// defer client.deinit() catch {};
///
/// var manager: Manager = .init(io, &client);
/// var future = try manager.start(
///     .{ .probe_scan_range = .{ .first_unit_id = 1, .last_unit_id = 32 } },
///     .{ .loop_delay = .fromMilliseconds(100) },
///     .{},
/// );
/// defer future.cancel(io) catch {};
/// ```
///
/// Failure:
/// - Emits a compile error when the strategy does not satisfy the manager API.
pub fn HamiltonArcManager(comptime ModbusTransport: type, comptime Strategy: anytype) type {
    assertManagerStrategy(ModbusTransport, Strategy);
    return Strategy(ModbusTransport);
}

test "manager options validates scan settings" {
    try (ManagerOptions{}).validate();

    try std.testing.expectError(error.InvalidProbeScanRange, (ManagerOptions{
        .probe_scan_range = .{
            .first_unit_id = 10,
            .last_unit_id = 9,
        },
    }).validate());
}
