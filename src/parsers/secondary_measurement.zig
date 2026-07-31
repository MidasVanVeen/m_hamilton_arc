const std = @import("std");
const types = @import("../types.zig");
const parse_unit = @import("unit.zig").parse_unit;
const parse_float = @import("float.zig").parse_float;
const parse_register_payload = @import("register_response.zig").parse_register_payload;

/// Parses a secondary measurement from a register response.
///
/// Caller:
/// - Must pass raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Extracts the byte-counted register payload.
/// - Requires the payload to include unit, value, and standard deviation fields.
/// - Parses the unit, current value, and standard deviation.
///
/// Failure:
/// - Returns register-payload parsing errors.
/// - Returns `error.NotEnoughData` when the payload is too short.
/// - Returns unit or float parsing errors from any parsed field.
pub fn parse_secondary_measurement_response(
    data: []const u8,
) !types.SecondaryMeasurement {
    const payload = try parse_register_payload(data);
    if (payload.len < 12) return error.NotEnoughData;

    const unit = try parse_unit(payload[0..4]);
    const value = try parse_float(payload[4..8]);
    const standard_deviation = try parse_float(payload[8..12]);

    return .{
        .value = value,
        .unit = unit,
        .standard_deviation = standard_deviation,
    };
}

test "parse secondary measurement response returns unit value and deviation" {
    const measurement = try parse_secondary_measurement_response(&.{
        12,
        0x00,
        0x04,
        0x00,
        0x00,
        0x00,
        0x00,
        0x3f,
        0x80,
        0x00,
        0x00,
        0x3f,
        0x00,
    });

    try std.testing.expectEqual(types.HamiltonArcUnit.celsius, measurement.unit);
    try std.testing.expectEqual(@as(f32, 1.0), measurement.value);
    try std.testing.expectEqual(@as(f32, 0.5), measurement.standard_deviation);
}

test "parse secondary measurement response rejects short payloads" {
    try std.testing.expectError(
        error.NotEnoughData,
        parse_secondary_measurement_response(&.{ 11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }),
    );
}
