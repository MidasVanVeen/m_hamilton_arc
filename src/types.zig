const std = @import("std");
const assert = std.debug.assert;

const measurement_hash_seed: u64 = 0;

/// Hamilton ARC physical-unit bit values.
///
/// Notes:
/// - Numeric enum values match the 32-bit unit bit values reported by probes.
/// - Values are not dense enum ordinals.
/// - Unknown or reserved unit bits are intentionally not represented.
pub const HamiltonArcUnit = enum(u32) {
    none = 0x0000_0001,

    kelvin = 0x0000_0002,
    celsius = 0x0000_0004,
    fahrenheit = 0x0000_0008,

    percent_vol = 0x0000_0010,
    percent_sat = 0x0000_0020,

    micro_gram_per_l = 0x0000_0040, // ug/l, ppb
    milli_gram_per_l = 0x0000_0080, // mg/l, ppm
    gram_per_l = 0x0000_0100,

    micro_siemens_cm = 0x0000_0200, // uS/cm
    milli_siemens_cm = 0x0000_0400, // mS/cm

    per_cm = 0x0000_0800, // 1/cm

    ph = 0x0000_1000,
    milli_volt_per_ph = 0x0000_2000, // mV/pH

    kilo_ohm = 0x0000_4000,
    mega_ohm = 0x0000_8000,

    pico_ampere = 0x0001_0000,
    nano_ampere = 0x0002_0000,
    micro_ampere = 0x0004_0000,
    milli_ampere = 0x0008_0000,

    micro_volt = 0x0010_0000,
    milli_volt = 0x0020_0000,
    volt = 0x0040_0000,

    millibar = 0x0080_0000,
    pascal = 0x0100_0000,

    ohm = 0x0200_0000,

    percent_per_c = 0x0400_0000,
    degree = 0x0800_0000,

    // 0x1000_0000 not used
    // 0x2000_0000 not used
    // 0x4000_0000 not used

    special = 0x8000_0000,
};

/// Fixed-width sensor-identification strings read from a probe.
///
/// Notes:
/// - Each field stores the raw 16-byte Hamilton ARC string payload.
/// - String fields may contain device padding or terminators exactly as reported.
pub const SensorIdentification = struct {
    sensor_ref: [16]u8,
    sensor_name: [16]u8,
    sensor_lot: [16]u8,
    sensor_lot_date: [16]u8,
    sensor_sn: [16]u8,
    manufacturer_part_1: [16]u8,
    manufacturer_part_2: [16]u8,
    sensor_type: [16]u8,
    power_supply: [16]u8,
    pressure_range: [16]u8,
    sensor_id: [16]u8,
    a_length: [16]u8,
    electrical_connection: [16]u8,
    process_connection: [16]u8,
    sensing_material: [16]u8,
};

/// Bitset of physical units supported by one primary measurement channel.
///
/// Fields:
/// - `value` stores the raw 32-bit Hamilton ARC unit bitset.
///
/// Notes:
/// - Use `array_of_units` to expand recognized set bits into `HamiltonArcUnit` values.
/// - Unknown or reserved set bits are ignored by expansion.
pub const AvailablePhysicalUnits = struct {
    value: u32,

    /// Expands the physical-unit bitset into concrete Hamilton ARC unit values.
    ///
    /// Caller:
    /// - Must pass a non-null output buffer with room for all 32 possible unit bits.
    ///
    /// Effects:
    /// - Iterates set bits in ascending bit order.
    /// - Converts recognized bit values into `HamiltonArcUnit` enum values.
    /// - Skips set bits that do not map to a known unit.
    /// - Returns the number of units written.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the output buffer pointer is null.
    pub fn array_of_units(self: @This(), out: *[32]HamiltonArcUnit) u6 {
        assert(@intFromPtr(out) != 0);

        var out_index: u6 = 0;
        var bit_index: u6 = 0;
        while (bit_index < 32) : (bit_index += 1) {
            const shift: u5 = @intCast(bit_index);
            if (((self.value >> shift) & 1) == 0) continue;

            const raw_unit: u32 = @as(u32, 1) << shift;
            const unit = std.enums.fromInt(HamiltonArcUnit, raw_unit) orelse continue;

            out[out_index] = unit;
            out_index +%= 1;
        }

        assert(out_index <= 32);
        return out_index;
    }
};

/// Bitset of primary and secondary measurement channels advertised by a probe.
///
/// Fields:
/// - `value` stores the raw 32-bit Hamilton ARC channel bitset.
///
/// Notes:
/// - Bits 0 through 5 represent primary measurement channels.
/// - Bits 6 through 21 represent secondary measurement channels.
/// - Helper methods expand the bitset into dense channel-index arrays.
pub const AvailableMeasurementChannels = struct {
    value: u32,

    /// Expands advertised primary measurement channels into channel indices.
    ///
    /// Caller:
    /// - Must pass a non-null output buffer with room for all six primary channels.
    ///
    /// Effects:
    /// - Checks primary channel bits 0 through 5 in ascending order.
    /// - Writes each advertised primary channel index into the output buffer.
    /// - Returns the number of indices written.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the output buffer pointer is null.
    pub fn pmc_array_of_indices(self: @This(), out: *[6]u3) u3 {
        assert(@intFromPtr(out) != 0);

        var out_index: u3 = 0;
        var channel_index: u3 = 0;
        while (channel_index < 6) : (channel_index += 1) {
            if (self.is_bit_set(channel_index)) {
                out[out_index] = channel_index;
                out_index +%= 1;
            }
        }

        assert(out_index <= 6);
        return out_index;
    }

    /// Expands advertised secondary measurement channels into channel indices.
    ///
    /// Caller:
    /// - Must pass a non-null output buffer with room for all 16 secondary channels.
    ///
    /// Effects:
    /// - Checks secondary channel bits 6 through 21 in ascending order.
    /// - Writes each advertised secondary channel index into the output buffer.
    /// - Returns the number of indices written.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the output buffer pointer is null.
    pub fn smc_array_of_indices(self: @This(), out: *[16]u4) u5 {
        assert(@intFromPtr(out) != 0);

        var out_index: u5 = 0;
        var channel_index: u5 = 0;
        while (channel_index < 16) : (channel_index += 1) {
            const channel_bit: u5 = channel_index + 6;
            if (self.is_bit_set(channel_bit)) {
                out[out_index] = @intCast(channel_index);
                out_index +%= 1;
            }
        }

        assert(out_index <= 16);
        return out_index;
    }

    /// Reports whether a raw measurement-channel bit is set.
    ///
    /// Caller:
    /// - Must pass a bit index below 32.
    ///
    /// Effects:
    /// - Reads one bit from the measurement-channel bitset.
    /// - Does not mutate the channel data.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the bit index is outside the bitset.
    fn is_bit_set(self: @This(), bit_index: u5) bool {
        assert(bit_index < 32);

        return ((self.value >> bit_index) & 1) == 1;
    }
};

/// Latest value and range for one primary measurement channel.
///
/// Fields:
/// - `value` is the current measured value.
/// - `unit` is the physical unit for the value and range.
/// - `range` stores the reported minimum and maximum measurement range.
pub const PrimaryMeasurement = struct {
    value: f32,
    unit: HamiltonArcUnit,
    range: struct {
        min: f32,
        max: f32,
    },

    /// Computes a stable hash for primary measurement change detection.
    ///
    /// Caller:
    /// - Must pass a non-null measurement pointer.
    ///
    /// Effects:
    /// - Hashes the measurement value, unit, and range fields.
    /// - Uses the shared measurement hash seed.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the measurement pointer is null.
    pub fn hash(self: *const @This()) u64 {
        assert(@intFromPtr(self) != 0);

        var hasher = std.hash.Wyhash.init(measurement_hash_seed);
        hasher.update(std.mem.asBytes(&self.value));
        hasher.update(std.mem.asBytes(&self.unit));
        hasher.update(std.mem.asBytes(&self.range.min));
        hasher.update(std.mem.asBytes(&self.range.max));

        return hasher.final();
    }
};

/// Latest value and standard deviation for one secondary measurement channel.
///
/// Fields:
/// - `value` is the current measured value.
/// - `unit` is the physical unit for the value.
/// - `standard_deviation` is the reported deviation for the measurement.
pub const SecondaryMeasurement = struct {
    value: f32,
    unit: HamiltonArcUnit,
    standard_deviation: f32,

    /// Computes a stable hash for secondary measurement change detection.
    ///
    /// Caller:
    /// - Must pass a non-null measurement pointer.
    ///
    /// Effects:
    /// - Hashes the measurement value, unit, and standard deviation fields.
    /// - Uses the shared measurement hash seed.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the measurement pointer is null.
    pub fn hash(self: *const @This()) u64 {
        assert(@intFromPtr(self) != 0);

        var hasher = std.hash.Wyhash.init(measurement_hash_seed);
        hasher.update(std.mem.asBytes(&self.value));
        hasher.update(std.mem.asBytes(&self.unit));
        hasher.update(std.mem.asBytes(&self.standard_deviation));

        return hasher.final();
    }
};

/// Hamilton ARC operator access levels.
///
/// Notes:
/// - Numeric enum values match the values written to the operator-level register.
/// - `password` returns the matching Hamilton ARC password for each level.
pub const OperatorLevel = enum(u8) {
    user = 0x03,
    administrator = 0x0C,
    specialist = 0x30,

    /// Returns the Hamilton ARC password associated with an operator level.
    ///
    /// Caller:
    /// - No preconditions.
    ///
    /// Effects:
    /// - Maps user, administrator, and specialist operator levels to their password values.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn password(self: @This()) u32 {
        return switch (self) {
            .user => 0,
            .administrator => 18111978,
            .specialist => 16021966,
        };
    }
};

test "primary measurement hash changes with measurement fields" {
    const first: PrimaryMeasurement = .{
        .value = 1.0,
        .unit = .celsius,
        .range = .{ .min = 0.0, .max = 10.0 },
    };
    const second = first;
    const third: PrimaryMeasurement = .{
        .value = 1.0,
        .unit = .celsius,
        .range = .{ .min = 0.0, .max = 11.0 },
    };

    try std.testing.expectEqual(first.hash(), second.hash());
    try std.testing.expect(first.hash() != third.hash());
}

test "secondary measurement hash changes with measurement fields" {
    const first: SecondaryMeasurement = .{
        .value = 1.0,
        .unit = .celsius,
        .standard_deviation = 0.1,
    };
    const second = first;
    const third: SecondaryMeasurement = .{
        .value = 1.0,
        .unit = .celsius,
        .standard_deviation = 0.2,
    };

    try std.testing.expectEqual(first.hash(), second.hash());
    try std.testing.expect(first.hash() != third.hash());
}

test "available physical units expands known set bits in bit order" {
    const available: AvailablePhysicalUnits = .{
        .value = @intFromEnum(HamiltonArcUnit.none) |
            @intFromEnum(HamiltonArcUnit.celsius) |
            @intFromEnum(HamiltonArcUnit.ph) |
            (@as(u32, 1) << 28),
    };

    var units: [32]HamiltonArcUnit = undefined;
    const count = available.array_of_units(&units);

    try std.testing.expectEqual(@as(u6, 3), count);
    try std.testing.expectEqual(HamiltonArcUnit.none, units[0]);
    try std.testing.expectEqual(HamiltonArcUnit.celsius, units[1]);
    try std.testing.expectEqual(HamiltonArcUnit.ph, units[2]);
}

test "available measurement channels expands primary and secondary indices" {
    const channels: AvailableMeasurementChannels = .{
        .value = (@as(u32, 1) << 0) |
            (@as(u32, 1) << 5) |
            (@as(u32, 1) << 6) |
            (@as(u32, 1) << 21),
    };

    var primary_indices: [6]u3 = undefined;
    const primary_count = channels.pmc_array_of_indices(&primary_indices);

    try std.testing.expectEqual(@as(u3, 2), primary_count);
    try std.testing.expectEqual(@as(u3, 0), primary_indices[0]);
    try std.testing.expectEqual(@as(u3, 5), primary_indices[1]);

    var secondary_indices: [16]u4 = undefined;
    const secondary_count = channels.smc_array_of_indices(&secondary_indices);

    try std.testing.expectEqual(@as(u5, 2), secondary_count);
    try std.testing.expectEqual(@as(u4, 0), secondary_indices[0]);
    try std.testing.expectEqual(@as(u4, 15), secondary_indices[1]);
}
