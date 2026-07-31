const std = @import("std");
const assert = std.debug.assert;

/// Lowest Modbus unit ID supported for Hamilton ARC probes.
pub const first_probe_unit_id: u8 = 1;
/// Highest Modbus unit ID supported for Hamilton ARC probes.
pub const last_probe_unit_id: u8 = 32;
/// Maximum number of probes addressable by the configured unit-id range.
pub const max_probe_count: u8 = last_probe_unit_id - first_probe_unit_id + 1;

/// Number of primary measurement channels supported by Hamilton ARC probes.
pub const primary_measurement_count: u8 = 6;
/// Number of secondary measurement channels supported by Hamilton ARC probes.
pub const secondary_measurement_count: u8 = 16;
/// Maximum Modbus timeout used for scan requests.
pub const scan_timeout_ms: u32 = 100;
/// Modbus timeout used for non-scan protocol requests.
pub const request_timeout_ms: u32 = 500;

comptime {
    assert(first_probe_unit_id == 1);
    assert(last_probe_unit_id >= first_probe_unit_id);
    assert(max_probe_count == 32);
    assert(primary_measurement_count == 6);
    assert(secondary_measurement_count == 16);
}

/// Asserts that a Modbus unit ID is within the Hamilton ARC probe range.
///
/// Caller:
/// - Should use this for internal contracts after public range validation.
///
/// Effects:
/// - Checks the unit ID against the configured first and last probe unit IDs.
///
/// Failure:
/// - Triggers an assertion failure when the unit ID is outside the supported range.
pub fn assert_unit_id_valid(unit_id: u8) void {
    assert(unit_id >= first_probe_unit_id);
    assert(unit_id <= last_probe_unit_id);
}

/// Asserts that a dense probe-store index maps to a supported probe unit ID.
///
/// Caller:
/// - Should use this for internal contracts after unit IDs have been converted to indices.
///
/// Effects:
/// - Checks that the index is below the maximum probe count.
/// - Checks that the index maps back into the configured probe unit-id range.
///
/// Failure:
/// - Triggers an assertion failure when the probe index is invalid.
pub fn assert_probe_index_valid(probe_index: u8) void {
    assert(probe_index < max_probe_count);
    assert(probe_index + first_probe_unit_id <= last_probe_unit_id);
}

test "valid unit ids and probe indexes satisfy config assertions" {
    assert_unit_id_valid(first_probe_unit_id);
    assert_unit_id_valid(last_probe_unit_id);
    assert_probe_index_valid(0);
    assert_probe_index_valid(max_probe_count - 1);
}
