const std = @import("std");

/// Register layout helpers and fixed read requests for Hamilton ARC probes.
pub const register_layout = @import("register_layout.zig");
/// Public Hamilton ARC value types, units, measurements, and metadata structs.
pub const types = @import("types.zig");
/// Re-export of the Modbus dependency used by this library.
pub const m_modbus = @import("m_modbus");

const config = @import("config.zig");
const events = @import("events.zig");
const manager = @import("manager.zig");
const probe = @import("probe.zig");
const probe_store = @import("probe_store.zig");
const scanner = @import("scanner.zig");
const simple_strategy = @import("strategies/simple.zig");

const parser_available_channels = @import("parsers/available_channels.zig");
const parser_available_physical_units = @import("parsers/available_physical_units.zig");
const parser_float = @import("parsers/float.zig");
const parser_operator_level = @import("parsers/operator_level.zig");
const parser_primary_measurement = @import("parsers/primary_measurement.zig");
const parser_register_response = @import("parsers/register_response.zig");
const parser_secondary_measurement = @import("parsers/secondary_measurement.zig");
const parser_string = @import("parsers/string.zig");
const parser_uint = @import("parsers/uint.zig");
const parser_unit = @import("parsers/unit.zig");

/// Lowest Modbus unit ID supported for Hamilton ARC probes.
pub const first_probe_unit_id = config.first_probe_unit_id;
/// Highest Modbus unit ID supported for Hamilton ARC probes.
pub const last_probe_unit_id = config.last_probe_unit_id;
/// Maximum number of probes addressable by the supported unit-id range.
pub const max_probe_count = config.max_probe_count;

/// Re-export of detected probe metadata and measurement storage.
pub const ProbeData = probe.ProbeData;
/// Re-export of manager-owned detected probe storage.
pub const HamiltonArcProbeStore = probe_store.HamiltonArcProbeStore;

/// Re-export of manager probe lifecycle event kinds.
pub const DiscoveryEvent = events.DiscoveryEvent;
/// Re-export of manager probe lifecycle messages.
pub const DiscoveryMessage = events.DiscoveryMessage;
/// Re-export of changed primary measurement entries.
pub const PrimaryMeasurementChange = events.PrimaryMeasurementChange;
/// Re-export of primary measurement change batches.
pub const PrimaryMeasurementMessage = events.PrimaryMeasurementMessage;
/// Re-export of changed secondary measurement entries.
pub const SecondaryMeasurementChange = events.SecondaryMeasurementChange;
/// Re-export of secondary measurement change batches.
pub const SecondaryMeasurementMessage = events.SecondaryMeasurementMessage;
/// Re-export of optional manager output queue configuration.
pub const ManagerQueues = events.ManagerQueues;

/// Re-export of options shared by all manager strategies.
pub const ManagerOptions = manager.ManagerOptions;
/// Re-export of fixed-interval manager behavior.
pub const SimpleManagerStrategy = simple_strategy.SimpleManagerStrategy;
/// Re-export of the compile-time manager strategy API check.
pub const assertManagerStrategy = manager.assertManagerStrategy;
/// Re-export of the thread-safe Hamilton ARC manager type factory.
pub const HamiltonArcManager = manager.HamiltonArcManager;

/// Re-export of public probe scan range configuration.
pub const ProbeScanOptions = scanner.ProbeScanOptions;

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(config);
    std.testing.refAllDecls(events);
    std.testing.refAllDecls(manager);
    std.testing.refAllDecls(probe);
    std.testing.refAllDecls(probe_store);
    std.testing.refAllDecls(scanner);
    std.testing.refAllDecls(simple_strategy);

    std.testing.refAllDecls(parser_available_channels);
    std.testing.refAllDecls(parser_available_physical_units);
    std.testing.refAllDecls(parser_float);
    std.testing.refAllDecls(parser_operator_level);
    std.testing.refAllDecls(parser_primary_measurement);
    std.testing.refAllDecls(parser_register_response);
    std.testing.refAllDecls(parser_secondary_measurement);
    std.testing.refAllDecls(parser_string);
    std.testing.refAllDecls(parser_uint);
    std.testing.refAllDecls(parser_unit);
}
