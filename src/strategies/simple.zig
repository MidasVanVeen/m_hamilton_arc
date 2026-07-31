const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;

const config = @import("../config.zig");
const events_mod = @import("../events.zig");
const m_modbus = @import("m_modbus");
const manager_mod = @import("../manager.zig");
const probe_store = @import("../probe_store.zig");
const protocol_mod = @import("../protocol.zig");
const scanner_mod = @import("../scanner.zig");

const HamiltonArcProbeStore = probe_store.HamiltonArcProbeStore;
const ManagerEvents = events_mod.ManagerEvents;
const ManagerQueues = events_mod.ManagerQueues;
const PrimaryMeasurementMessage = events_mod.PrimaryMeasurementMessage;
const SecondaryMeasurementMessage = events_mod.SecondaryMeasurementMessage;
const ManagerOptions = manager_mod.ManagerOptions;

const first_probe_unit_id = config.first_probe_unit_id;
const max_probe_count = config.max_probe_count;
const primary_measurement_count = config.primary_measurement_count;
const secondary_measurement_count = config.secondary_measurement_count;

/// Computes a fixed measurement deadline.
///
/// Caller:
/// - Must pass a non-negative timestamp and interval.
///
/// Effects:
/// - Adds `interval` to `now_ns`.
/// - Saturates at the maximum timestamp when the addition overflows.
///
/// Failure:
/// - Triggers an assertion failure for negative inputs.
fn next_measurement_ns(now_ns: i96, interval: Io.Duration) i96 {
    assert(now_ns >= 0);
    assert(interval.nanoseconds >= 0);
    return std.math.add(i96, now_ns, interval.nanoseconds) catch std.math.maxInt(i96);
}

/// Fixed-interval manager strategy.
///
/// Fields:
/// - `io` provides concurrency, timing, and synchronization operations.
/// - `mutex` serializes access to manager-owned probe and scanner state.
/// - `probe_store_condition` wakes readers after probe-store changes.
/// - `probe_store_generation` versions observable probe-store state.
/// - `probes` stores detected probe metadata and measurements.
/// - `scanner` owns protocol access used for discovery and measurement requests.
/// - `events` accumulates one management tick of queue output.
/// - `consecutive_measurement_failures` tracks recoverable request failures.
/// - `rediscover_needed` gives rediscovery priority on the next tick.
/// - `next_missing_probe_scan_unit_id` stores the incremental scan cursor.
/// - `next_primary_measurement_ns` schedules the next primary pass.
/// - `next_secondary_measurement_ns` schedules the next secondary pass.
///
/// Notes:
/// - Primary and secondary measurements use one global deadline each.
/// - Every due measurement pass refreshes all currently detected probes.
/// - The mutex protects probe storage, scanning, and measurement updates.
///
/// Caller:
/// - Must pass the transport type used by the Modbus client.
///
/// Effects:
/// - Returns a manager structure implementing fixed-interval management.
/// - Binds scanner and protocol types to `ModbusTransport`.
///
/// Failure:
/// - Does not return errors directly.
///
pub fn SimpleManagerStrategy(comptime ModbusTransport: type) type {
    const ModbusClient = m_modbus.ModbusClient(ModbusTransport);
    const HamiltonArcProbeScanner = scanner_mod.HamiltonArcProbeScanner(ModbusTransport);

    return struct {
        const Self = @This();

        /// Configures fixed-interval manager behavior.
        ///
        /// Fields:
        /// - `loop_delay` controls the delay between management ticks.
        /// - `missing_probe_scan_chunk_size` bounds missing-probe work per idle tick.
        /// - `primary_measurement_interval` schedules global primary refresh passes.
        /// - `secondary_measurement_interval` schedules global secondary refresh passes.
        /// - `rediscover_after_measurement_failures` sets the recovery threshold.
        ///
        /// Notes:
        /// - A zero missing-probe chunk disables intermittent missing scans.
        /// - A zero measurement interval requests that measurement on every tick.
        /// - A zero rediscovery threshold disables failure-triggered rediscovery.
        pub const StrategyOptions = struct {
            loop_delay: Io.Duration = .fromMilliseconds(250),
            missing_probe_scan_chunk_size: u8 = 3,
            primary_measurement_interval: Io.Duration = .fromSeconds(1),
            secondary_measurement_interval: Io.Duration = .fromSeconds(5),
            rediscover_after_measurement_failures: u8 = 3,

            /// Validates simple-strategy options supplied at runtime.
            ///
            /// Caller:
            /// - Should call before starting the manager with caller-provided options.
            ///
            /// Effects:
            /// - Validates loop timing, scan chunk size, and measurement intervals.
            ///
            /// Failure:
            /// - Returns the corresponding option error when a value is invalid.
            pub fn validate(options: StrategyOptions) error{
                InvalidLoopDelay,
                InvalidMeasurementInterval,
                InvalidMissingProbeScanChunkSize,
            }!void {
                if (options.loop_delay.nanoseconds <= 0) return error.InvalidLoopDelay;
                if (options.missing_probe_scan_chunk_size > max_probe_count) {
                    return error.InvalidMissingProbeScanChunkSize;
                }
                if (options.primary_measurement_interval.nanoseconds < 0 or
                    options.secondary_measurement_interval.nanoseconds < 0)
                {
                    return error.InvalidMeasurementInterval;
                }
                options.assert_valid();
            }

            /// Asserts that simple-strategy options satisfy internal invariants.
            ///
            /// Caller:
            /// - Must only call after options have been validated or constructed internally.
            ///
            /// Effects:
            /// - Asserts timing, scan chunk, and measurement interval bounds.
            ///
            /// Failure:
            /// - Triggers an assertion failure when an option is invalid.
            pub fn assert_valid(options: StrategyOptions) void {
                assert(options.loop_delay.nanoseconds > 0);
                assert(options.missing_probe_scan_chunk_size <= max_probe_count);
                assert(options.primary_measurement_interval.nanoseconds >= 0);
                assert(options.secondary_measurement_interval.nanoseconds >= 0);
            }
        };

        io: Io,
        mutex: Io.Mutex = .init,
        probe_store_condition: Io.Condition = .init,
        probe_store_generation: u64 = 0,
        probes: HamiltonArcProbeStore,
        scanner: HamiltonArcProbeScanner,
        events: ManagerEvents = .{},
        consecutive_measurement_failures: u8 = 0,
        rediscover_needed: bool = false,
        next_missing_probe_scan_unit_id: u8 = first_probe_unit_id,
        next_primary_measurement_ns: i96 = 0,
        next_secondary_measurement_ns: i96 = 0,

        /// Locked read access to the manager-owned probe store.
        ///
        /// Fields:
        /// - `store` points at the current probe store while the guard is locked.
        /// - `generation` identifies the observed probe-store version.
        ///
        /// Notes:
        /// - The store pointer is invalid after calling `unlock`.
        /// - Hold the guard only while copying or reading the required probe data.
        pub const ProbeStoreGuard = struct {
            manager: *Self,
            store: *const HamiltonArcProbeStore,
            generation: u64,

            /// Releases locked probe-store access.
            ///
            /// Caller:
            /// - Must call exactly once for each guard returned by the manager.
            /// - Must not read through `store` after unlocking.
            ///
            /// Effects:
            /// - Releases the manager mutex.
            ///
            /// Failure:
            /// - Does not return errors.
            pub fn unlock(guard: ProbeStoreGuard) void {
                guard.manager.mutex.unlock(guard.manager.io);
            }
        };

        /// Creates a manager around an existing Modbus client.
        ///
        /// Caller:
        /// - Must pass a non-null client pointer.
        /// - Must keep the client alive for at least as long as the manager.
        ///
        /// Effects:
        /// - Initializes an empty probe store.
        /// - Initializes the scanner and protocol stack using the provided client.
        ///
        /// Failure:
        /// - Does not return errors.
        pub fn init(io: Io, client: *ModbusClient) Self {
            assert(@intFromPtr(client) != 0);

            return .{
                .io = io,
                .probes = .init(),
                .scanner = .init(client),
            };
        }

        /// Locks and returns direct read access to the current probe store.
        ///
        /// Caller:
        /// - Must call `unlock` on the returned guard.
        /// - Must not retain pointers into the store after unlocking.
        ///
        /// Effects:
        /// - Takes the manager mutex.
        /// - Returns the current probe-store pointer and generation.
        ///
        /// Failure:
        /// - Does not return errors.
        pub fn lock_probe_store(self: *Self) ProbeStoreGuard {
            self.mutex.lockUncancelable(self.io);
            return .{
                .manager = self,
                .store = &self.probes,
                .generation = self.probe_store_generation,
            };
        }

        /// Waits until the probe store changes, then returns locked read access.
        ///
        /// Caller:
        /// - Must pass the generation from the last observed `ProbeStoreGuard`.
        /// - Must call `unlock` on the returned guard.
        /// - Must not retain pointers into the store after unlocking.
        ///
        /// Effects:
        /// - Takes the manager mutex.
        /// - Waits on a condition variable while the store generation is unchanged.
        /// - Returns the current probe-store pointer and updated generation.
        ///
        /// Failure:
        /// - Returns `error.Canceled` if the wait is canceled.
        pub fn wait_for_probe_store_change(
            self: *Self,
            last_generation: u64,
        ) Io.Cancelable!ProbeStoreGuard {
            self.mutex.lockUncancelable(self.io);
            errdefer self.mutex.unlock(self.io);

            while (self.probe_store_generation == last_generation) {
                try self.probe_store_condition.wait(self.io, &self.mutex);
            }

            return .{
                .manager = self,
                .store = &self.probes,
                .generation = self.probe_store_generation,
            };
        }

        /// Starts the manager loop in a concurrent task.
        ///
        /// Caller:
        /// - Must provide valid manager and strategy options.
        /// - Must keep the manager and Modbus client alive until the returned future completes.
        /// - Must cancel or await the returned future before destroying shared resources.
        ///
        /// Effects:
        /// - Spawns `manage` with the provided options and queue set.
        /// - Returns the future for cancellation or completion handling.
        ///
        /// Failure:
        /// - Returns option validation errors before spawning the task.
        /// - Returns an `Io.ConcurrentError` if the task cannot be started.
        /// - Runtime scan, queue, or cancellation errors are reported through the returned future.
        pub fn start(
            self: *Self,
            manager_options: ManagerOptions,
            strategy_options: StrategyOptions,
            queues: ManagerQueues,
        ) anyerror!Io.Future(anyerror!void) {
            try manager_options.validate();
            try strategy_options.validate();
            queues.assert_valid();

            return try self.io.concurrent(
                Self.manage,
                .{ self, manager_options, strategy_options, queues },
            );
        }

        /// Runs the manager's infinite control loop in the current task.
        ///
        /// Caller:
        /// - Must provide valid manager and strategy options.
        /// - Must keep the manager and Modbus client alive until the task is canceled or fails.
        /// - Normally called indirectly through `start`.
        ///
        /// Effects:
        /// - Performs an initial scan of the configured probe range before the periodic loop.
        /// - Publishes discovery events from the initial scan before the first sleep.
        /// - Repeatedly sleeps for `strategy_options.loop_delay`, runs a tick, and publishes events.
        ///
        /// Failure:
        /// - Policy validation, initial scan, and queue publishing errors are returned.
        /// - Unrecoverable per-tick transport errors are returned.
        /// - Recoverable per-tick scan and measurement errors are handled inside the tick.
        pub fn manage(
            self: *Self,
            manager_options: ManagerOptions,
            strategy_options: StrategyOptions,
            queues: ManagerQueues,
        ) anyerror!void {
            try manager_options.validate();
            try strategy_options.validate();
            queues.assert_valid();

            self.consecutive_measurement_failures = 0;
            self.rediscover_needed = false;
            self.next_missing_probe_scan_unit_id =
                manager_options.probe_scan_range.first_unit_id;
            self.events.reset();
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);

                const old_probes_bitset = self.probes.bitset;
                try self.scanner.rescan_all(&self.probes, manager_options.probe_scan_range);
                const now_ns = Io.Timestamp.now(self.io, .awake).nanoseconds;
                self.next_primary_measurement_ns = now_ns;
                self.next_secondary_measurement_ns = now_ns;
                self.events.add_discovery_changes(old_probes_bitset, self.probes.bitset);
                if (!old_probes_bitset.eql(self.probes.bitset) or
                    self.probes.bitset.count() > 0)
                {
                    self.mark_probe_store_changed_locked();
                }
            }
            try self.events.publish(self.io, &queues);

            while (true) {
                assert(strategy_options.loop_delay.nanoseconds > 0);
                try self.io.sleep(strategy_options.loop_delay, .awake);

                self.events.reset();
                try self.manage_tick(manager_options, strategy_options);
                try self.events.publish(self.io, &queues);
            }
        }

        /// Runs one fixed-interval management decision.
        ///
        /// Caller:
        /// - Must pass validated manager and strategy options.
        /// - Must not hold the manager mutex.
        ///
        /// Effects:
        /// - Gives pending rediscovery priority over scheduled work.
        /// - Scans for missing probes only when no measurement pass is due.
        /// - Runs each due global measurement pass.
        ///
        /// Failure:
        /// - Returns unrecoverable scanner or protocol errors.
        fn manage_tick(
            self: *Self,
            manager_options: ManagerOptions,
            strategy_options: StrategyOptions,
        ) anyerror!void {
            const now_ns = Io.Timestamp.now(self.io, .awake).nanoseconds;

            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            if (self.rediscover_needed) {
                try self.rediscover_locked(manager_options);
                return;
            }

            const primary_due = now_ns >= self.next_primary_measurement_ns;
            const secondary_due = now_ns >= self.next_secondary_measurement_ns;
            if (!primary_due and !secondary_due and
                strategy_options.missing_probe_scan_chunk_size > 0)
            {
                try self.manage_missing_scan_locked(manager_options, strategy_options);
            }
            if (primary_due) {
                try self.manage_primary_measurements_locked(strategy_options, now_ns);
            }
            if (secondary_due and !self.rediscover_needed) {
                try self.manage_secondary_measurements_locked(strategy_options, now_ns);
            }
        }

        /// Rediscovers probes currently marked as detected.
        ///
        /// Caller:
        /// - Must hold the manager mutex.
        /// - Must pass validated manager options.
        ///
        /// Effects:
        /// - Rescans detected probes and records discovery changes.
        /// - Resets recovery state, the missing-scan cursor, and measurement deadlines.
        /// - Notifies probe-store waiters when existing probe state may have changed.
        ///
        /// Failure:
        /// - Returns unrecoverable scanner errors.
        /// - Logs and consumes recoverable scanner errors.
        fn rediscover_locked(self: *Self, manager_options: ManagerOptions) anyerror!void {
            const old_probes_bitset = self.probes.bitset;

            _ = self.scanner.rescan_detected(&self.probes) catch |err| {
                if (!protocol_mod.error_is_recoverable(err)) return err;
                std.log.warn("Failed to rediscover probes: {}", .{err});
            };

            self.consecutive_measurement_failures = 0;
            self.rediscover_needed = false;
            self.next_missing_probe_scan_unit_id =
                manager_options.probe_scan_range.first_unit_id;
            const now_ns = Io.Timestamp.now(self.io, .awake).nanoseconds;
            self.next_primary_measurement_ns = now_ns;
            self.next_secondary_measurement_ns = now_ns;
            self.events.add_discovery_changes(old_probes_bitset, self.probes.bitset);
            if (!old_probes_bitset.eql(self.probes.bitset) or old_probes_bitset.count() > 0) {
                self.mark_probe_store_changed_locked();
            }
        }

        /// Scans the next configured chunk of unit IDs that are absent from the probe store.
        ///
        /// Caller:
        /// - Must hold the manager mutex.
        /// - `strategy_options.missing_probe_scan_chunk_size` must be non-zero.
        /// - `next_missing_probe_scan_unit_id` must be inside the manager scan range.
        ///
        /// Effects:
        /// - Attempts a bounded missing-probe scan without blocking scheduled measurements.
        /// - Advances `next_missing_probe_scan_unit_id`, wrapping after the range end.
        /// - Appends discovery events for probes found by this scan.
        ///
        /// Failure:
        /// - Returns unrecoverable transport errors.
        /// - Scan errors are logged and do not stop the manager loop.
        fn manage_missing_scan_locked(
            self: *Self,
            manager_options: ManagerOptions,
            strategy_options: StrategyOptions,
        ) anyerror!void {
            manager_options.assert_valid();
            strategy_options.assert_valid();
            assert(strategy_options.missing_probe_scan_chunk_size > 0);
            config.assert_unit_id_valid(self.next_missing_probe_scan_unit_id);
            assert(
                self.next_missing_probe_scan_unit_id >=
                    manager_options.probe_scan_range.first_unit_id,
            );
            assert(
                self.next_missing_probe_scan_unit_id <=
                    manager_options.probe_scan_range.last_unit_id,
            );

            const old_probes_bitset = self.probes.bitset;
            const scan_first_unit_id = self.next_missing_probe_scan_unit_id;
            const scan_span_max =
                manager_options.probe_scan_range.last_unit_id - scan_first_unit_id + 1;
            const scan_span = @min(
                strategy_options.missing_probe_scan_chunk_size,
                scan_span_max,
            );
            const scan_last_unit_id = scan_first_unit_id + scan_span - 1;

            assert(scan_span > 0);
            config.assert_unit_id_valid(scan_last_unit_id);

            _ = self.scanner.scan_missing(&self.probes, .{
                .first_unit_id = scan_first_unit_id,
                .last_unit_id = scan_last_unit_id,
                .max_found = strategy_options.missing_probe_scan_chunk_size,
            }) catch |err| recoverable_scan: {
                if (!protocol_mod.error_is_recoverable(err)) return err;
                std.log.warn("Failed to scan missing probes: {}", .{err});
                break :recoverable_scan 0;
            };

            const scan_wrapped =
                scan_last_unit_id == manager_options.probe_scan_range.last_unit_id;
            self.next_missing_probe_scan_unit_id = if (scan_wrapped)
                manager_options.probe_scan_range.first_unit_id
            else
                scan_last_unit_id + 1;
            self.events.add_discovery_changes(old_probes_bitset, self.probes.bitset);
            if (!old_probes_bitset.eql(self.probes.bitset)) {
                const now_ns = Io.Timestamp.now(self.io, .awake).nanoseconds;
                self.next_primary_measurement_ns = now_ns;
                self.next_secondary_measurement_ns = now_ns;
                self.mark_probe_store_changed_locked();
            }
        }

        /// Requests primary measurements for every detected probe and emits change messages.
        ///
        /// Caller:
        /// - Must hold the manager mutex.
        /// - Probe store entries must match the active probe bitset.
        ///
        /// Effects:
        /// - Snapshots old primary measurement hashes before each request.
        /// - Refreshes primary measurements for every detected probe.
        /// - Resets consecutive measurement failures after a successful request.
        /// - Appends primary measurement messages for changed values.
        ///
        /// Failure:
        /// - Returns unrecoverable transport errors.
        /// - Per-probe request errors are logged and do not stop the measurement pass.
        /// - Repeated failures mark rediscovery as configured by the strategy.
        fn manage_primary_measurements_locked(
            self: *Self,
            strategy_options: StrategyOptions,
            pass_start_ns: i96,
        ) anyerror!void {
            self.next_primary_measurement_ns = next_measurement_ns(
                pass_start_ns,
                strategy_options.primary_measurement_interval,
            );

            var probe_store_changed = false;
            var probe_iterator = self.probes.mutable_iterator();
            while (probe_iterator.next()) |probe| {
                const unit_id = probe.unit_id;

                var indices: [primary_measurement_count]u3 = undefined;
                const count = probe.available_channels.pmc_array_of_indices(&indices);

                assert(count <= primary_measurement_count);
                assert(probe.unit_id >= first_probe_unit_id);
                const old_hashes = probe.primary_measurement_hashes(indices[0..count]);

                self.scanner.protocol.request_all_primary_measurements(probe) catch |err| {
                    if (!protocol_mod.error_is_recoverable(err)) return err;

                    self.measurement_failed(strategy_options);
                    std.log.warn("Failed to request primary measurements for {d}: {}", .{
                        unit_id,
                        err,
                    });
                    continue;
                };

                self.consecutive_measurement_failures = 0;
                const message = PrimaryMeasurementMessage.from_probe_changes(
                    probe,
                    indices[0..count],
                    &old_hashes,
                );
                if (message.change_count > 0) {
                    self.events.add_primary(message);
                    probe_store_changed = true;
                }
            }

            if (probe_store_changed) self.mark_probe_store_changed_locked();
        }

        /// Requests secondary measurements for every detected probe and emits change messages.
        ///
        /// Caller:
        /// - Must hold the manager mutex.
        /// - Probe store entries must match the active probe bitset.
        ///
        /// Effects:
        /// - Snapshots old secondary measurement hashes before each request.
        /// - Refreshes secondary measurements for every detected probe.
        /// - Resets consecutive measurement failures after a successful request.
        /// - Appends secondary measurement messages for changed values.
        ///
        /// Failure:
        /// - Returns unrecoverable transport errors.
        /// - Per-probe request errors are logged and do not stop the measurement pass.
        /// - Repeated failures mark rediscovery as configured by the strategy.
        fn manage_secondary_measurements_locked(
            self: *Self,
            strategy_options: StrategyOptions,
            pass_start_ns: i96,
        ) anyerror!void {
            self.next_secondary_measurement_ns = next_measurement_ns(
                pass_start_ns,
                strategy_options.secondary_measurement_interval,
            );

            var probe_store_changed = false;
            var probe_iterator = self.probes.mutable_iterator();
            while (probe_iterator.next()) |probe| {
                const unit_id = probe.unit_id;

                var indices: [secondary_measurement_count]u4 = undefined;
                const count = probe.available_channels.smc_array_of_indices(&indices);

                assert(count <= secondary_measurement_count);
                assert(probe.unit_id >= first_probe_unit_id);
                const old_hashes = probe.secondary_measurement_hashes(indices[0..count]);

                self.scanner.protocol.request_all_secondary_measurements(probe) catch |err| {
                    if (!protocol_mod.error_is_recoverable(err)) return err;

                    self.measurement_failed(strategy_options);
                    std.log.warn("Failed to request secondary measurements for {d}: {}", .{
                        unit_id,
                        err,
                    });
                    continue;
                };

                self.consecutive_measurement_failures = 0;
                const message = SecondaryMeasurementMessage.from_probe_changes(
                    probe,
                    indices[0..count],
                    &old_hashes,
                );
                if (message.change_count > 0) {
                    self.events.add_secondary(message);
                    probe_store_changed = true;
                }
            }

            if (probe_store_changed) self.mark_probe_store_changed_locked();
        }

        /// Records one recoverable measurement failure.
        ///
        /// Caller:
        /// - Must pass validated strategy options.
        /// - Must hold the manager mutex.
        ///
        /// Effects:
        /// - Saturating-increments the consecutive failure count.
        /// - Requests rediscovery when the configured threshold is reached.
        ///
        /// Failure:
        /// - Does not return errors.
        fn measurement_failed(self: *Self, strategy_options: StrategyOptions) void {
            if (self.consecutive_measurement_failures < std.math.maxInt(u8)) {
                self.consecutive_measurement_failures += 1;
            }
            if (strategy_options.rediscover_after_measurement_failures > 0 and
                self.consecutive_measurement_failures >=
                    strategy_options.rediscover_after_measurement_failures)
            {
                self.rediscover_needed = true;
            }
        }

        /// Marks the manager-owned probe store as changed.
        ///
        /// Caller:
        /// - Must hold the manager mutex.
        ///
        /// Effects:
        /// - Advances the probe-store generation with wrapping arithmetic.
        /// - Wakes all tasks waiting for a probe-store change.
        ///
        /// Failure:
        /// - Does not return errors.
        fn mark_probe_store_changed_locked(self: *Self) void {
            self.probe_store_generation +%= 1;
            self.probe_store_condition.broadcast(self.io);
        }
    };
}

test "simple schedule uses fixed intervals" {
    try std.testing.expectEqual(
        @as(i96, 115),
        next_measurement_ns(105, .fromNanoseconds(10)),
    );
}

test "strategy options validates timing settings" {
    const FakeTransport = @import("../testing/fake_modbus.zig").FakeArcTransport;
    const StrategyOptions = SimpleManagerStrategy(FakeTransport).StrategyOptions;

    try (StrategyOptions{}).validate();
    try std.testing.expectError(error.InvalidLoopDelay, (StrategyOptions{
        .loop_delay = .fromNanoseconds(0),
    }).validate());
    try std.testing.expectError(error.InvalidMissingProbeScanChunkSize, (StrategyOptions{
        .missing_probe_scan_chunk_size = max_probe_count + 1,
    }).validate());
    try std.testing.expectError(error.InvalidMeasurementInterval, (StrategyOptions{
        .primary_measurement_interval = .fromNanoseconds(-1),
    }).validate());
    try std.testing.expectError(error.InvalidMeasurementInterval, (StrategyOptions{
        .secondary_measurement_interval = .fromNanoseconds(-1),
    }).validate());
}

test "simple manager schedules rediscovery after configured measurement failures" {
    const FakeTransport = @import("../testing/fake_modbus.zig").FakeArcTransport;
    const Manager = SimpleManagerStrategy(FakeTransport);
    const strategy_options: Manager.StrategyOptions = .{
        .rediscover_after_measurement_failures = 2,
    };
    var manager: Manager = undefined;
    manager.consecutive_measurement_failures = 0;
    manager.rediscover_needed = false;

    manager.measurement_failed(strategy_options);
    try std.testing.expectEqual(@as(u8, 1), manager.consecutive_measurement_failures);
    try std.testing.expect(!manager.rediscover_needed);

    manager.measurement_failed(strategy_options);
    try std.testing.expectEqual(@as(u8, 2), manager.consecutive_measurement_failures);
    try std.testing.expect(manager.rediscover_needed);
}
