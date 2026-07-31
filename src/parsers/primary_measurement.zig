const std = @import("std");
const types = @import("../types.zig");
const parse_unit = @import("unit.zig").parse_unit;
const parse_float = @import("float.zig").parse_float;
const parse_register_payload = @import("register_response.zig").parse_register_payload;

/// Parses a primary measurement from a register response.
///
/// Caller:
/// - Must pass raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Extracts the byte-counted register payload.
/// - Requires the payload to include unit, value, and range fields.
/// - Parses the unit, current value, minimum range, and maximum range.
///
/// Failure:
/// - Returns register-payload parsing errors.
/// - Returns `error.NotEnoughData` when the payload is too short.
/// - Returns unit or float parsing errors from any parsed field.
pub fn parse_primary_measurement_response(
    data: []const u8,
) !types.PrimaryMeasurement {
    const payload = try parse_register_payload(data);
    if (payload.len < 20) return error.NotEnoughData;

    const unit = try parse_unit(payload[0..4]);
    const value = try parse_float(payload[4..8]);

    const min = try parse_float(payload[12..16]);
    const max = try parse_float(payload[16..20]);

    return .{ .value = value, .unit = unit, .range = .{ .min = min, .max = max } };
}

test "parse primary measurement response returns unit value and range" {
    const measurement = try parse_primary_measurement_response(&.{
        20,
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
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x41,
        0x20,
    });

    try std.testing.expectEqual(types.HamiltonArcUnit.celsius, measurement.unit);
    try std.testing.expectEqual(@as(f32, 1.0), measurement.value);
    try std.testing.expectEqual(@as(f32, 0.0), measurement.range.min);
    try std.testing.expectEqual(@as(f32, 10.0), measurement.range.max);
}

test "parse primary measurement response rejects short payloads" {
    try std.testing.expectError(
        error.NotEnoughData,
        parse_primary_measurement_response(&.{
            19,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
        }),
    );
}
