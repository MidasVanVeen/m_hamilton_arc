const std = @import("std");
const types = @import("../types.zig");
const parse_register_payload = @import("register_response.zig").parse_register_payload;
const parse_uint = @import("uint.zig").parse_uint;

/// Parses the available-physical-units bitset from a register response.
///
/// Caller:
/// - Must pass raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Extracts the byte-counted register payload.
/// - Parses the payload as a Hamilton ARC 32-bit bitset.
/// - Returns the bitset wrapped as `AvailablePhysicalUnits`.
///
/// Failure:
/// - Returns register-payload or integer parsing errors.
pub fn parse_available_physical_units_response(
    data: []const u8,
) !types.AvailablePhysicalUnits {
    const payload = try parse_register_payload(data);

    return .{ .value = try parse_uint(payload) };
}

test "parse available physical units response returns unit bitset" {
    const units = try parse_available_physical_units_response(&.{ 4, 0x10, 0x05, 0x00, 0x00 });

    try std.testing.expectEqual(@as(u32, 0x0000_1005), units.value);
}

test "parse available physical units response rejects short payloads" {
    try std.testing.expectError(
        error.NotEnoughData,
        parse_available_physical_units_response(&.{ 3, 0x10, 0x05, 0x00 }),
    );
}
