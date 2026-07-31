const std = @import("std");
const types = @import("../types.zig");
const parse_uint = @import("uint.zig").parse_uint;

/// Parses a Hamilton ARC unit enum from a 32-bit unit bit value.
///
/// Caller:
/// - Must pass at least four response payload bytes.
///
/// Effects:
/// - Reuses `parse_uint` for Hamilton ARC word ordering.
/// - Converts the parsed bit value into a `HamiltonArcUnit`.
///
/// Failure:
/// - Returns `error.NotEnoughData` from `parse_uint` when the payload is too short.
/// - Returns `error.UnmatchedEnumValue` when the bit value is not a known unit.
pub fn parse_unit(data: []const u8) !types.HamiltonArcUnit {
    const raw = try parse_uint(data);

    const unit = std.enums.fromInt(
        types.HamiltonArcUnit,
        raw,
    ) orelse return error.UnmatchedEnumValue;

    return unit;
}

test "parse unit returns matching Hamilton unit" {
    const unit = try parse_unit(&.{ 0x00, 0x04, 0x00, 0x00 });

    try std.testing.expectEqual(types.HamiltonArcUnit.celsius, unit);
}

test "parse unit rejects unknown unit bit" {
    try std.testing.expectError(
        error.UnmatchedEnumValue,
        parse_unit(&.{ 0x00, 0x00, 0x10, 0x00 }),
    );
}
