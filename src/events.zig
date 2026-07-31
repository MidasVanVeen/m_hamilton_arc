const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;

const config = @import("config.zig");
const probe_mod = @import("probe.zig");
const probe_store = @import("probe_store.zig");
const types = @import("types.zig");

const ProbeData = probe_mod.ProbeData;
const ProbeBitSet = probe_store.ProbeBitSet;

const first_probe_unit_id = config.first_probe_unit_id;
const max_probe_count = config.max_probe_count;
const primary_measurement_count = config.primary_measurement_count;
const secondary_measurement_count = config.secondary_measurement_count;

/// Probe lifecycle event published by the manager.
///
/// Values:
/// - `discovered` means a probe is now present after a scan.
/// - `disconnected` means a previously tracked probe no longer responded.
pub const DiscoveryEvent = enum {
    discovered,
    disconnected,
};

/// Probe lifecycle message published by the manager.
///
/// Fields:
/// - `unit_id` identifies the probe that changed lifecycle state.
/// - `event` identifies whether the probe was discovered or disconnected.
pub const DiscoveryMessage = struct {
    unit_id: u8,
    event: DiscoveryEvent,
};

/// One changed primary measurement for one probe.
///
/// Fields:
/// - `unit_id` identifies the probe whose measurement changed.
/// - `index` is the primary measurement channel index.
/// - `measurement` is the latest primary measurement value.
pub const PrimaryMeasurementChange = struct {
    unit_id: u8,
    index: u3,
    measurement: types.PrimaryMeasurement,
};

/// Batch of primary measurement changes for one probe measurement refresh.
///
/// Fields:
/// - `change_count` is the number of populated entries in `changes`.
/// - `changes` stores changed primary measurements by append order.
///
/// Notes:
/// - Unused entries in `changes` are undefined.
/// - `change_count` may be zero when no requested measurement changed.
pub const PrimaryMeasurementMessage = struct {
    change_count: u8 = 0,
    changes: [primary_measurement_count]PrimaryMeasurementChange = undefined,

    /// Builds a primary-measurement message from changed probe measurements.
    ///
    /// Caller:
    /// - Must pass probe data with current primary measurements populated.
    /// - Must pass indices for advertised primary channels only.
    /// - Must pass old hashes indexed by primary channel.
    ///
    /// Effects:
    /// - Hashes each requested current primary measurement.
    /// - Adds one change entry for each measurement whose hash differs.
    /// - Leaves unused change slots undefined.
    /// - Returns a message whose `change_count` may be zero.
    ///
    /// Failure:
    /// - Triggers an assertion failure if too many changes are recorded.
    pub fn from_probe_changes(
        probe: *const ProbeData,
        indices: []const u3,
        old_hashes: *const [primary_measurement_count]u64,
    ) PrimaryMeasurementMessage {
        var message: PrimaryMeasurementMessage = .{
            .change_count = 0,
            .changes = undefined,
        };

        for (indices) |index| {
            const measurement = probe.pmc_measurements[index];
            const new_hash = measurement.hash();
            if (new_hash == old_hashes[index]) continue;

            message.changes[message.change_count] = .{
                .unit_id = probe.unit_id,
                .index = index,
                .measurement = measurement,
            };
            message.change_count += 1;
        }

        assert(message.change_count <= primary_measurement_count);
        return message;
    }
};

/// One changed secondary measurement for one probe.
///
/// Fields:
/// - `unit_id` identifies the probe whose measurement changed.
/// - `index` is the secondary measurement channel index.
/// - `measurement` is the latest secondary measurement value.
pub const SecondaryMeasurementChange = struct {
    unit_id: u8,
    index: u4,
    measurement: types.SecondaryMeasurement,
};

/// Batch of secondary measurement changes for one probe measurement refresh.
///
/// Fields:
/// - `change_count` is the number of populated entries in `changes`.
/// - `changes` stores changed secondary measurements by append order.
///
/// Notes:
/// - Unused entries in `changes` are undefined.
/// - `change_count` may be zero when no requested measurement changed.
pub const SecondaryMeasurementMessage = struct {
    change_count: u8 = 0,
    changes: [secondary_measurement_count]SecondaryMeasurementChange = undefined,

    /// Builds a secondary-measurement message from changed probe measurements.
    ///
    /// Caller:
    /// - Must pass probe data with current secondary measurements populated.
    /// - Must pass indices for advertised secondary channels only.
    /// - Must pass old hashes indexed by secondary channel.
    ///
    /// Effects:
    /// - Hashes each requested current secondary measurement.
    /// - Adds one change entry for each measurement whose hash differs.
    /// - Leaves unused change slots undefined.
    /// - Returns a message whose `change_count` may be zero.
    ///
    /// Failure:
    /// - Triggers an assertion failure if too many changes are recorded.
    pub fn from_probe_changes(
        probe: *const ProbeData,
        indices: []const u4,
        old_hashes: *const [secondary_measurement_count]u64,
    ) SecondaryMeasurementMessage {
        var message: SecondaryMeasurementMessage = .{
            .change_count = 0,
            .changes = undefined,
        };

        for (indices) |index| {
            const measurement = probe.smc_measurements[index];
            const new_hash = measurement.hash();
            if (new_hash == old_hashes[index]) continue;

            message.changes[message.change_count] = .{
                .unit_id = probe.unit_id,
                .index = index,
                .measurement = measurement,
            };
            message.change_count += 1;
        }

        assert(message.change_count <= secondary_measurement_count);
        return message;
    }
};

/// Optional output queues used by the manager to publish user-visible events.
///
/// Fields:
/// - `discovery_queue` receives probe discovered and disconnected messages.
/// - `primary_measurement_queue` receives changed primary measurements.
/// - `secondary_measurement_queue` receives changed secondary measurements.
///
/// Notes:
/// - Null queue fields are ignored.
/// - Present queues must hold at least one message per possible probe.
pub const ManagerQueues = struct {
    discovery_queue: ?*Io.Queue(DiscoveryMessage) = null,
    primary_measurement_queue: ?*Io.Queue(PrimaryMeasurementMessage) = null,
    secondary_measurement_queue: ?*Io.Queue(SecondaryMeasurementMessage) = null,

    /// Asserts that every configured manager queue can hold one manager tick of messages.
    ///
    /// Caller:
    /// - Must call before starting or running the manager with caller-provided queues.
    ///
    /// Effects:
    /// - Allows any queue field to be null.
    /// - Requires present queues to have capacity for the maximum probe count.
    ///
    /// Failure:
    /// - Triggers an assertion failure when a configured queue is too small.
    pub fn assert_valid(queues: ManagerQueues) void {
        if (queues.discovery_queue) |queue| assert(queue.capacity() >= max_probe_count);
        if (queues.primary_measurement_queue) |queue| assert(queue.capacity() >= max_probe_count);
        if (queues.secondary_measurement_queue) |queue| assert(queue.capacity() >= max_probe_count);
    }
};

/// Accumulates manager events before they are published to optional queues.
///
/// Fields:
/// - Discovery, primary, and secondary counts mark populated message entries.
/// - Message arrays store one tick of pending manager output.
///
/// Notes:
/// - Message array storage is reused between ticks.
/// - Call `reset` before constructing a new tick's event batch.
pub const ManagerEvents = struct {
    discovery_count: u8 = 0,
    discovery_messages: [max_probe_count]DiscoveryMessage = undefined,
    primary_count: u8 = 0,
    primary_messages: [max_probe_count]PrimaryMeasurementMessage = undefined,
    secondary_count: u8 = 0,
    secondary_messages: [max_probe_count]SecondaryMeasurementMessage = undefined,

    /// Clears accumulated manager events before building the next tick result.
    ///
    /// Caller:
    /// - Should call once at the start of each manager tick.
    /// - Must not expect previous message payload storage to be zeroed.
    ///
    /// Effects:
    /// - Resets discovery, primary, and secondary message counts to zero.
    /// - Leaves message arrays unchanged until overwritten by new events.
    ///
    /// Failure:
    /// - Does not return errors.
    pub fn reset(events: *ManagerEvents) void {
        events.discovery_count = 0;
        events.primary_count = 0;
        events.secondary_count = 0;
    }

    /// Appends one discovery message to the current event batch.
    ///
    /// Caller:
    /// - Must pass a valid discovery message unit ID.
    /// - Must ensure the batch has room for another discovery message.
    ///
    /// Effects:
    /// - Writes the message at the next discovery slot.
    /// - Increments the discovery message count.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the batch is full or the unit ID is invalid.
    fn add_discovery(events: *ManagerEvents, message: DiscoveryMessage) void {
        assert(events.discovery_count < max_probe_count);
        config.assert_unit_id_valid(message.unit_id);

        events.discovery_messages[events.discovery_count] = message;
        events.discovery_count += 1;
    }

    /// Adds discovery and disconnection messages from two probe-presence snapshots.
    ///
    /// Caller:
    /// - Must pass old and new probe bitsets from the same probe store indexing scheme.
    /// - Must ensure enough discovery-message capacity for all changed bits.
    ///
    /// Effects:
    /// - Adds disconnected events for bits present in the old snapshot but absent in the new one.
    /// - Adds discovered events for bits present in the new snapshot but absent in the old one.
    ///
    /// Failure:
    /// - Triggers an assertion failure through `add_discovery` if too many events are added.
    pub fn add_discovery_changes(
        events: *ManagerEvents,
        old_probes_bitset: ProbeBitSet,
        new_probes_bitset: ProbeBitSet,
    ) void {
        const disconnected = old_probes_bitset.differenceWith(new_probes_bitset);
        events.add_discovery_events(disconnected, .disconnected);

        const discovered = new_probes_bitset.differenceWith(old_probes_bitset);
        events.add_discovery_events(discovered, .discovered);
    }

    /// Appends one discovery message for each set bit in a probe-presence bitset.
    ///
    /// Caller:
    /// - Must pass a bitset using the probe store's dense index layout.
    /// - Must ensure enough discovery-message capacity for all set bits.
    ///
    /// Effects:
    /// - Iterates set probe bits in ascending index order.
    /// - Converts each probe index to its unit ID.
    /// - Appends the provided discovery event for each unit ID.
    ///
    /// Failure:
    /// - Triggers an assertion failure through `add_discovery` if capacity or IDs are invalid.
    fn add_discovery_events(
        events: *ManagerEvents,
        probes_bitset: ProbeBitSet,
        event: DiscoveryEvent,
    ) void {
        var probe_iterator = probes_bitset.iterator(.{
            .kind = .set,
            .direction = .forward,
        });
        while (probe_iterator.next()) |probe_index_raw| {
            const probe_index: u8 = @intCast(probe_index_raw);
            events.add_discovery(.{
                .unit_id = probe_index + first_probe_unit_id,
                .event = event,
            });
        }
    }

    /// Appends one non-empty primary-measurement message to the current event batch.
    ///
    /// Caller:
    /// - Must pass a message with at least one changed primary measurement.
    /// - Must ensure the batch has room for another primary message.
    ///
    /// Effects:
    /// - Writes the message at the next primary-message slot.
    /// - Increments the primary message count.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the batch is full or the message is empty.
    pub fn add_primary(events: *ManagerEvents, message: PrimaryMeasurementMessage) void {
        assert(events.primary_count < max_probe_count);
        assert(message.change_count > 0);
        assert(message.change_count <= primary_measurement_count);

        events.primary_messages[events.primary_count] = message;
        events.primary_count += 1;
    }

    /// Appends one non-empty secondary-measurement message to the current event batch.
    ///
    /// Caller:
    /// - Must pass a message with at least one changed secondary measurement.
    /// - Must ensure the batch has room for another secondary message.
    ///
    /// Effects:
    /// - Writes the message at the next secondary-message slot.
    /// - Increments the secondary message count.
    ///
    /// Failure:
    /// - Triggers an assertion failure when the batch is full or the message is empty.
    pub fn add_secondary(events: *ManagerEvents, message: SecondaryMeasurementMessage) void {
        assert(events.secondary_count < max_probe_count);
        assert(message.change_count > 0);
        assert(message.change_count <= secondary_measurement_count);

        events.secondary_messages[events.secondary_count] = message;
        events.secondary_count += 1;
    }

    /// Publishes the accumulated manager event batch to configured queues.
    ///
    /// Caller:
    /// - Must pass queues that satisfy `ManagerQueues.assert_valid`.
    /// - May leave any queue unset to ignore that event category.
    ///
    /// Effects:
    /// - Sends discovery messages to the discovery queue when configured.
    /// - Sends primary measurement messages to the primary queue when configured.
    /// - Sends secondary measurement messages to the secondary queue when configured.
    /// - Does not clear the event batch after publishing.
    ///
    /// Failure:
    /// - Returns queue write errors from any configured queue.
    pub fn publish(events: *const ManagerEvents, io: Io, queues: *const ManagerQueues) !void {
        if (queues.discovery_queue) |queue| {
            try publish_queue(
                io,
                queue,
                events.discovery_messages[0..events.discovery_count],
            );
        }
        if (queues.primary_measurement_queue) |queue| {
            try publish_queue(
                io,
                queue,
                events.primary_messages[0..events.primary_count],
            );
        }
        if (queues.secondary_measurement_queue) |queue| {
            try publish_queue(
                io,
                queue,
                events.secondary_messages[0..events.secondary_count],
            );
        }
    }
};

/// Writes a non-empty message slice to one queue.
///
/// Caller:
/// - Must pass no more than the maximum probe count of messages.
/// - Must pass a queue with capacity for the maximum probe count.
///
/// Effects:
/// - Returns immediately for an empty message slice.
/// - Attempts one queue write for the full message slice.
///
/// Failure:
/// - Returns queue write errors.
/// - Returns `error.QueueFull` if the queue accepts only part of the slice.
fn publish_queue(io: Io, queue: anytype, messages: anytype) !void {
    if (messages.len == 0) return;
    assert(messages.len <= max_probe_count);
    assert(queue.capacity() >= max_probe_count);

    const written = try queue.put(io, messages, 0);
    if (written != messages.len) return error.QueueFull;
}

test "manager events records discovery changes from bitsets" {
    var old_probes_bitset: ProbeBitSet = .initEmpty();
    old_probes_bitset.set(0);
    old_probes_bitset.set(2);

    var new_probes_bitset: ProbeBitSet = .initEmpty();
    new_probes_bitset.set(2);
    new_probes_bitset.set(4);

    var events: ManagerEvents = .{};
    events.add_discovery_changes(old_probes_bitset, new_probes_bitset);

    try std.testing.expectEqual(@as(u8, 2), events.discovery_count);
    try std.testing.expectEqual(@as(u8, 1), events.discovery_messages[0].unit_id);
    try std.testing.expectEqual(DiscoveryEvent.disconnected, events.discovery_messages[0].event);
    try std.testing.expectEqual(@as(u8, 5), events.discovery_messages[1].unit_id);
    try std.testing.expectEqual(DiscoveryEvent.discovered, events.discovery_messages[1].event);
}

test "primary measurement message includes only changed indices" {
    var probe: ProbeData = undefined;
    probe.unit_id = 7;
    probe.pmc_measurements[0] = .{
        .value = 1.0,
        .unit = .celsius,
        .range = .{ .min = 0.0, .max = 10.0 },
    };
    probe.pmc_measurements[2] = .{
        .value = 2.0,
        .unit = .ph,
        .range = .{ .min = 0.0, .max = 14.0 },
    };

    var old_hashes: [primary_measurement_count]u64 = undefined;
    old_hashes[0] = probe.pmc_measurements[0].hash();
    old_hashes[2] = probe.pmc_measurements[2].hash() ^ 1;

    const indices = [_]u3{ 0, 2 };
    const message = PrimaryMeasurementMessage.from_probe_changes(&probe, &indices, &old_hashes);

    try std.testing.expectEqual(@as(u8, 1), message.change_count);
    try std.testing.expectEqual(@as(u8, 7), message.changes[0].unit_id);
    try std.testing.expectEqual(@as(u3, 2), message.changes[0].index);
    try std.testing.expectEqual(@as(f32, 2.0), message.changes[0].measurement.value);
    try std.testing.expectEqual(types.HamiltonArcUnit.ph, message.changes[0].measurement.unit);
}

test "secondary measurement message includes only changed indices" {
    var probe: ProbeData = undefined;
    probe.unit_id = 8;
    probe.smc_measurements[1] = .{
        .value = 3.0,
        .unit = .milli_volt,
        .standard_deviation = 0.1,
    };
    probe.smc_measurements[4] = .{
        .value = 4.0,
        .unit = .celsius,
        .standard_deviation = 0.2,
    };

    var old_hashes: [secondary_measurement_count]u64 = undefined;
    old_hashes[1] = probe.smc_measurements[1].hash();
    old_hashes[4] = probe.smc_measurements[4].hash() ^ 1;

    const indices = [_]u4{ 1, 4 };
    const message = SecondaryMeasurementMessage.from_probe_changes(&probe, &indices, &old_hashes);

    try std.testing.expectEqual(@as(u8, 1), message.change_count);
    try std.testing.expectEqual(@as(u8, 8), message.changes[0].unit_id);
    try std.testing.expectEqual(@as(u4, 4), message.changes[0].index);
    try std.testing.expectEqual(@as(f32, 4.0), message.changes[0].measurement.value);
    try std.testing.expectEqual(types.HamiltonArcUnit.celsius, message.changes[0].measurement.unit);
}
