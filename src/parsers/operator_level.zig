const std = @import("std");
const types = @import("../types.zig");
const parse_register_payload = @import("register_response.zig").parse_register_payload;
const parse_uint = @import("uint.zig").parse_uint;

/// Parses the operator level from a register response.
///
/// Caller:
/// - Must pass raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Extracts the byte-counted register payload.
/// - Parses the payload as a Hamilton ARC 32-bit operator-level value.
/// - Converts the value into an `OperatorLevel`.
///
/// Failure:
/// - Returns register-payload or integer parsing errors.
/// - Returns `error.InvalidOperatorLevel` when the value is not a known operator level.
pub fn parse_operator_level_response(data: []const u8) !types.OperatorLevel {
    const payload = try parse_register_payload(data);
    const raw = try parse_uint(payload);

    return std.enums.fromInt(types.OperatorLevel, raw) orelse error.InvalidOperatorLevel;
}

test "parse operator level response returns matching level" {
    const operator_level = try parse_operator_level_response(&.{ 4, 0x00, 0x30, 0x00, 0x00 });

    try std.testing.expectEqual(types.OperatorLevel.specialist, operator_level);
}

test "parse operator level response rejects unknown level" {
    try std.testing.expectError(
        error.InvalidOperatorLevel,
        parse_operator_level_response(&.{ 4, 0x00, 0x31, 0x00, 0x00 }),
    );
}
