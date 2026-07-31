const std = @import("std");
const assert = std.debug.assert;

const config = @import("config.zig");
const types = @import("types.zig");

const primary_measurement_count = config.primary_measurement_count;
const secondary_measurement_count = config.secondary_measurement_count;

/// Stores static metadata and latest measurements for one detected probe.
///
/// Fields:
/// - `unit_id` is the Modbus unit ID used to address the probe.
/// - Sensor identification and channel metadata are populated during discovery.
/// - Primary and secondary measurement arrays store the latest values by channel index.
///
/// Notes:
/// - Only indices advertised by `available_channels` contain meaningful metadata or values.
/// - Measurement arrays are updated in-place by the manager measurement loop.
pub const ProbeData = struct {
    unit_id: u8,
    sensor_identification: types.SensorIdentification,
    available_channels: types.AvailableMeasurementChannels,
    pmc_descriptions: [primary_measurement_count][16]u8,
    smc_descriptions: [secondary_measurement_count][16]u8,
    pmc_available_units: [primary_measurement_count]types.AvailablePhysicalUnits,
    pmc_measurements: [primary_measurement_count]types.PrimaryMeasurement,
    smc_measurements: [secondary_measurement_count]types.SecondaryMeasurement,

    /// Hashes selected primary measurements for change detection.
    ///
    /// Caller:
    /// - Must pass probe data with a valid unit ID.
    /// - Must pass no more than the primary measurement count of indices.
    ///
    /// Effects:
    /// - Hashes each requested primary measurement in place by its channel index.
    /// - Leaves entries for unrequested indices undefined in the returned array.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the probe unit ID or index count is invalid.
    pub fn primary_measurement_hashes(
        probe: *const ProbeData,
        indices: []const u3,
    ) [primary_measurement_count]u64 {
        config.assert_unit_id_valid(probe.unit_id);
        assert(indices.len <= primary_measurement_count);

        var hashes: [primary_measurement_count]u64 = undefined;
        for (indices) |index| {
            hashes[index] = probe.pmc_measurements[index].hash();
        }

        return hashes;
    }

    /// Hashes selected secondary measurements for change detection.
    ///
    /// Caller:
    /// - Must pass probe data with a valid unit ID.
    /// - Must pass no more than the secondary measurement count of indices.
    ///
    /// Effects:
    /// - Hashes each requested secondary measurement in place by its channel index.
    /// - Leaves entries for unrequested indices undefined in the returned array.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the probe unit ID or index count is invalid.
    pub fn secondary_measurement_hashes(
        probe: *const ProbeData,
        indices: []const u4,
    ) [secondary_measurement_count]u64 {
        config.assert_unit_id_valid(probe.unit_id);
        assert(indices.len <= secondary_measurement_count);

        var hashes: [secondary_measurement_count]u64 = undefined;
        for (indices) |index| {
            hashes[index] = probe.smc_measurements[index].hash();
        }

        return hashes;
    }
};
