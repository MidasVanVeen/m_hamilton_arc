const std = @import("std");
const parse_register_payload = @import("register_response.zig").parse_register_payload;

/// Parses a fixed 16-byte Hamilton ARC string from a register response.
///
/// Caller:
/// - Must pass raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Extracts the byte-counted register payload.
/// - Requires the payload to be exactly 16 bytes.
/// - Swaps bytes within each 16-bit Modbus register into string byte order.
///
/// Failure:
/// - Returns register-payload parsing errors.
/// - Returns `error.InvalidRegisterAlignment` for odd payload lengths.
/// - Returns `error.NotEnoughData` when the payload is not exactly 16 bytes.
pub fn parse_string_response(data: []const u8) ![16]u8 {
    var buffer: [16]u8 = undefined;
    const payload = try parse_register_payload(data);
    const len = payload.len;

    if (len % 2 != 0) {
        return error.InvalidRegisterAlignment;
    }

    if (len != buffer.len) {
        return error.NotEnoughData;
    }

    var source_index: u5 = 0;
    var target_index: u5 = 0;

    while (target_index < len) : ({
        source_index += 2;
        target_index += 2;
    }) {
        // Swap bytes within each 16-bit Modbus register.
        buffer[target_index] = payload[source_index + 1];
        buffer[target_index + 1] = payload[source_index];
    }

    return buffer;
}

test "parse string response swaps bytes within Modbus registers" {
    const value = try parse_string_response(&.{
        16,
        'B',
        'A',
        'D',
        'C',
        'F',
        'E',
        'H',
        'G',
        'J',
        'I',
        'L',
        'K',
        'N',
        'M',
        'P',
        'O',
    });

    try std.testing.expectEqualSlices(u8, "ABCDEFGHIJKLMNOP", value[0..]);
}

test "parse string response rejects invalid string lengths" {
    try std.testing.expectError(
        error.InvalidRegisterAlignment,
        parse_string_response(&.{ 3, 'B', 'A', 'C' }),
    );
    try std.testing.expectError(
        error.NotEnoughData,
        parse_string_response(&.{ 2, 'B', 'A' }),
    );
}
