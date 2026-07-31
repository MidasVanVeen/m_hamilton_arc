const std = @import("std");
const assert = std.debug.assert;

const config = @import("config.zig");
const probe_mod = @import("probe.zig");

const ProbeData = probe_mod.ProbeData;

const first_probe_unit_id = config.first_probe_unit_id;
const max_probe_count = config.max_probe_count;

/// Fixed-size bitset used to track active probe-store slots.
pub const ProbeBitSet = std.StaticBitSet(max_probe_count);

// The manager serializes this store with one mutex; the store has no lock of its own.
/// Dense fixed-capacity store for detected probe data.
///
/// Fields:
/// - `items` stores probe data by dense index, derived from unit ID.
/// - `bitset` marks which item slots currently contain detected probes.
///
/// Notes:
/// - Unit ID `first_probe_unit_id` maps to index zero.
/// - The store does not lock internally; the manager serializes access with one mutex.
/// - Slots whose bit is clear may contain undefined or stale data.
pub const HamiltonArcProbeStore = struct {
    const bitset_iterator_options: std.bit_set.IteratorOptions = .{
        .kind = .set,
        .direction = .forward,
    };

    items: [max_probe_count]ProbeData = undefined,
    bitset: ProbeBitSet = .initEmpty(),

    /// Iterates present probes in ascending unit-id order.
    ///
    /// Fields:
    /// - `store` points to the probe store being iterated.
    /// - `bitset_iterator` tracks the next present dense probe index.
    pub const Iterator = struct {
        store: *const HamiltonArcProbeStore,
        bitset_iterator: ProbeBitSet.Iterator(bitset_iterator_options),

        /// Returns the next present probe, or null when iteration is complete.
        ///
        /// Caller:
        /// - Must serialize access externally if another task may mutate the store.
        ///
        /// Effects:
        /// - Advances to the next present probe slot.
        /// - Returns a const pointer to the stored probe data.
        ///
        /// Failure:
        /// - Triggers an assertion failure if store contents do not match the bitset.
        pub fn next(iter: *Iterator) ?*const ProbeData {
            const probe_index_raw = iter.bitset_iterator.next() orelse return null;
            const probe_index: u8 = @intCast(probe_index_raw);
            config.assert_probe_index_valid(probe_index);
            assert(iter.store.items[probe_index].unit_id == probe_index + first_probe_unit_id);

            return &iter.store.items[probe_index];
        }
    };

    /// Iterates present probes mutably in ascending unit-id order.
    ///
    /// Fields:
    /// - `store` points to the probe store being iterated.
    /// - `bitset_iterator` tracks the next present dense probe index.
    pub const MutableIterator = struct {
        store: *HamiltonArcProbeStore,
        bitset_iterator: ProbeBitSet.Iterator(bitset_iterator_options),

        /// Returns the next present probe, or null when iteration is complete.
        ///
        /// Caller:
        /// - Must serialize access externally if another task may read or mutate the store.
        ///
        /// Effects:
        /// - Advances to the next present probe slot.
        /// - Returns a mutable pointer to the stored probe data.
        ///
        /// Failure:
        /// - Triggers an assertion failure if store contents do not match the bitset.
        pub fn next(iter: *MutableIterator) ?*ProbeData {
            const probe_index_raw = iter.bitset_iterator.next() orelse return null;
            const probe_index: u8 = @intCast(probe_index_raw);
            config.assert_probe_index_valid(probe_index);
            assert(iter.store.items[probe_index].unit_id == probe_index + first_probe_unit_id);

            return &iter.store.items[probe_index];
        }
    };

    /// Creates an empty probe store.
    ///
    /// Caller:
    /// - No preconditions.
    ///
    /// Effects:
    /// - Initializes the detected-probe bitset to empty.
    /// - Leaves probe storage memory undefined until each slot is marked present.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn init() HamiltonArcProbeStore {
        return .{
            .items = undefined,
            .bitset = .initEmpty(),
        };
    }

    /// Returns an iterator over present probes.
    ///
    /// Caller:
    /// - Must serialize access externally if another task may mutate the store.
    ///
    /// Effects:
    /// - Creates an iterator starting at the lowest present unit ID.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn iterator(store: *const HamiltonArcProbeStore) Iterator {
        return .{
            .store = store,
            .bitset_iterator = store.bitset.iterator(bitset_iterator_options),
        };
    }

    /// Returns a mutable iterator over present probes.
    ///
    /// Caller:
    /// - Must serialize access externally if another task may read or mutate the store.
    ///
    /// Effects:
    /// - Creates a mutable iterator starting at the lowest present unit ID.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn mutable_iterator(store: *HamiltonArcProbeStore) MutableIterator {
        return .{
            .store = store,
            .bitset_iterator = store.bitset.iterator(bitset_iterator_options),
        };
    }

    /// Reports whether a unit ID is currently marked present in the store.
    ///
    /// Caller:
    /// - Must pass a driver-supported unit ID.
    ///
    /// Effects:
    /// - Converts the unit ID to the store's dense probe index.
    /// - Reads the detected-probe bitset without mutating the store.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the unit ID is outside the supported range.
    pub fn has_unit_id(store: *const HamiltonArcProbeStore, unit_id: u8) bool {
        config.assert_unit_id_valid(unit_id);

        const probe_index = unit_id - first_probe_unit_id;
        return store.bitset.isSet(probe_index);
    }

    /// Returns probe data for a present unit ID.
    ///
    /// Caller:
    /// - Must pass a driver-supported unit ID.
    /// - Must serialize access externally if another task may mutate the store.
    ///
    /// Effects:
    /// - Converts the unit ID to the store's dense probe index.
    /// - Returns null when the probe is not currently marked present.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the unit ID is outside the supported range.
    pub fn probe_from_unit_id(
        store: *const HamiltonArcProbeStore,
        unit_id: u8,
    ) ?*const ProbeData {
        config.assert_unit_id_valid(unit_id);

        const probe_index = unit_id - first_probe_unit_id;
        if (!store.bitset.isSet(probe_index)) return null;
        assert(store.items[probe_index].unit_id == unit_id);

        return &store.items[probe_index];
    }

    /// Stores newly discovered probe data at the slot derived from its unit ID.
    ///
    /// Caller:
    /// - Must pass a driver-supported unit ID.
    /// - Must only store into an empty slot.
    /// - Must pass probe data whose `unit_id` matches the target unit ID.
    ///
    /// Effects:
    /// - Converts the unit ID to the store's dense probe index.
    /// - Writes probe data into that slot.
    /// - Marks the slot present in the detected-probe bitset.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the unit ID, slot state, or probe data is invalid.
    pub fn store_probe_data(
        store: *HamiltonArcProbeStore,
        unit_id: u8,
        probe: ProbeData,
    ) void {
        config.assert_unit_id_valid(unit_id);

        const probe_index = unit_id - first_probe_unit_id;
        assert(!store.bitset.isSet(probe_index));
        assert(probe.unit_id == unit_id);

        store.items[probe_index] = probe;
        store.bitset.set(probe_index);
        assert(store.bitset.isSet(probe_index));
    }

    /// Returns mutable probe data for a present probe index.
    ///
    /// Caller:
    /// - Must pass a valid dense probe index.
    /// - Must only request an index currently marked present.
    ///
    /// Effects:
    /// - Verifies that the stored probe unit ID matches the requested index.
    /// - Returns a pointer to the stored probe data.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the index is invalid or not present.
    pub fn probe_at_index(store: *HamiltonArcProbeStore, probe_index: u8) *ProbeData {
        config.assert_probe_index_valid(probe_index);
        assert(store.bitset.isSet(probe_index));
        assert(store.items[probe_index].unit_id == probe_index + first_probe_unit_id);

        return &store.items[probe_index];
    }

    /// Copies all currently detected unit IDs into a caller-provided fixed buffer.
    ///
    /// Caller:
    /// - Must pass a buffer with room for the maximum probe count.
    /// - Must serialize access externally if another task may mutate the store.
    ///
    /// Effects:
    /// - Iterates present probes in ascending unit-id order.
    /// - Returns the number of unit IDs written.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn detected_unit_ids(
        store: *const HamiltonArcProbeStore,
        unit_ids: *[max_probe_count]u8,
    ) u8 {
        var unit_id_count: u8 = 0;

        var probe_iterator = store.iterator();
        while (probe_iterator.next()) |probe| {
            unit_ids[unit_id_count] = probe.unit_id;
            unit_id_count += 1;
        }

        assert(unit_id_count == store.bitset.count());
        return unit_id_count;
    }

    /// Removes all detected probes from the store.
    ///
    /// Caller:
    /// - Must serialize access externally if another task may read or mutate the store.
    ///
    /// Effects:
    /// - Clears the detected-probe bitset.
    /// - Leaves probe storage memory unchanged but unreachable through present-probe accessors.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn clear(store: *HamiltonArcProbeStore) void {
        store.bitset = .initEmpty();
        assert(store.bitset.count() == 0);
    }
};

test "probe store maps unit ids to dense slots and iterates in unit order" {
    var store: HamiltonArcProbeStore = .init();

    var probe_three: ProbeData = undefined;
    probe_three.unit_id = 3;
    var probe_one: ProbeData = undefined;
    probe_one.unit_id = 1;

    store.store_probe_data(3, probe_three);
    store.store_probe_data(1, probe_one);

    try std.testing.expect(store.has_unit_id(1));
    try std.testing.expect(!store.has_unit_id(2));
    try std.testing.expect(store.has_unit_id(3));
    try std.testing.expect(store.probe_from_unit_id(2) == null);
    try std.testing.expectEqual(@as(u8, 1), store.probe_from_unit_id(1).?.unit_id);
    try std.testing.expectEqual(@as(u8, 3), store.probe_at_index(2).unit_id);

    var unit_ids: [max_probe_count]u8 = undefined;
    const unit_id_count = store.detected_unit_ids(&unit_ids);

    try std.testing.expectEqual(@as(u8, 2), unit_id_count);
    try std.testing.expectEqual(@as(u8, 1), unit_ids[0]);
    try std.testing.expectEqual(@as(u8, 3), unit_ids[1]);

    var iterator = store.iterator();
    try std.testing.expectEqual(@as(u8, 1), iterator.next().?.unit_id);
    try std.testing.expectEqual(@as(u8, 3), iterator.next().?.unit_id);
    try std.testing.expect(iterator.next() == null);

    var mutable_iterator = store.mutable_iterator();
    mutable_iterator.next().?.unit_id = 1;
    mutable_iterator.next().?.unit_id = 3;
    try std.testing.expect(mutable_iterator.next() == null);

    store.clear();
    try std.testing.expect(!store.has_unit_id(1));
    try std.testing.expect(!store.has_unit_id(3));
    try std.testing.expectEqual(@as(usize, 0), store.bitset.count());
}
