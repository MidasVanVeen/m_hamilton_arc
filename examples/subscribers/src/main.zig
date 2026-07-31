const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;

const influx = @import("influx.zig");
const mqtt = @import("mqtt.zig");
const redis = @import("redis.zig");

const common = @import("examples_common");
const m_hamilton_arc = @import("m_hamilton_arc");
const m_modbus = m_hamilton_arc.m_modbus;

const ModbusRTUTransport = m_modbus.TimedModbusRTU(2_000, 30);
const ModbusTCPTransport = m_modbus.TimedModbusTCP(2_000, 8, 4, 30);

const queue_capacity = 128;
const drain_batch_count = 32;

const ManagerResult = union(enum) {
    manager: anyerror!void,
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var args = try std.process.Args.Iterator.initAllocator(
        init.minimal.args,
        gpa,
    );
    defer args.deinit();

    const config = parse_args(&args) catch |err| {
        print_usage();
        return err;
    };

    switch (config.common_config.transport) {
        .tcp => |endpoint| try run_tcp_transport(ModbusTCPTransport, io, gpa, config, endpoint),
        .rtu_over_tcp => |endpoint| try run_tcp_transport(
            ModbusRTUTransport,
            io,
            gpa,
            config,
            endpoint,
        ),
        .rtu => |path| try run_rtu(io, gpa, config, path),
    }
}

const Config = struct {
    common_config: common.Config,
    subscriber_config: SubscriberConfig,
};

const SubscriberConfig = struct {
    influx_enabled: bool = false,
    redis_enabled: bool = false,
    mqtt_enabled: bool = false,
    influx_options: influx.Options = .{},
    redis_options: redis.Options = .{},
    mqtt_options: mqtt.Options = .{},
};

fn parse_args(args: *std.process.Args.Iterator) !Config {
    var common_parse: common.ParseState = .{};
    var subscriber_config: SubscriberConfig = .{};

    _ = args.skip();
    while (args.next()) |argument| {
        if (try common_parse.parse_arg(args, argument)) {
            continue;
        } else if (try parse_subscriber_arg(args, &subscriber_config, argument)) {
            continue;
        } else {
            return error.InvalidArguments;
        }
    }

    return .{
        .common_config = try common_parse.finish(),
        .subscriber_config = subscriber_config,
    };
}

fn parse_subscriber_arg(
    args: *std.process.Args.Iterator,
    config: *SubscriberConfig,
    argument: []const u8,
) !bool {
    if (std.mem.eql(u8, argument, "--influx")) {
        config.influx_enabled = true;
        config.influx_options.endpoint = try common.parse_endpoint(try common.next_arg(args));
    } else if (std.mem.eql(u8, argument, "--redis")) {
        config.redis_enabled = true;
        config.redis_options.endpoint = try common.parse_endpoint(try common.next_arg(args));
    } else if (std.mem.eql(u8, argument, "--mqtt")) {
        config.mqtt_enabled = true;
        config.mqtt_options.endpoint = try common.parse_endpoint(try common.next_arg(args));
    } else if (try parse_influx_arg(args, config, argument)) {
        return true;
    } else if (try parse_redis_arg(args, config, argument)) {
        return true;
    } else if (try parse_mqtt_arg(args, config, argument)) {
        return true;
    } else {
        return false;
    }

    return true;
}

fn parse_influx_arg(
    args: *std.process.Args.Iterator,
    config: *SubscriberConfig,
    argument: []const u8,
) !bool {
    if (std.mem.eql(u8, argument, "--influx-org")) {
        config.influx_options.org = try common.next_arg(args);
    } else if (std.mem.eql(u8, argument, "--influx-bucket")) {
        config.influx_options.bucket = try common.next_arg(args);
    } else if (std.mem.eql(u8, argument, "--influx-token")) {
        config.influx_options.token = try common.next_arg(args);
    } else {
        return false;
    }

    config.influx_enabled = true;
    return true;
}

fn parse_redis_arg(
    args: *std.process.Args.Iterator,
    config: *SubscriberConfig,
    argument: []const u8,
) !bool {
    if (std.mem.eql(u8, argument, "--redis-channel")) {
        config.redis_options.channel = try common.next_arg(args);
    } else {
        return false;
    }

    config.redis_enabled = true;
    return true;
}

fn parse_mqtt_arg(
    args: *std.process.Args.Iterator,
    config: *SubscriberConfig,
    argument: []const u8,
) !bool {
    if (std.mem.eql(u8, argument, "--mqtt-topic")) {
        config.mqtt_options.topic = try common.next_arg(args);
    } else if (std.mem.eql(u8, argument, "--mqtt-client-id")) {
        config.mqtt_options.client_id = try common.next_arg(args);
    } else {
        return false;
    }

    config.mqtt_enabled = true;
    return true;
}

fn run_tcp_transport(
    comptime ModbusTransport: type,
    io: Io,
    allocator: std.mem.Allocator,
    config: Config,
    endpoint: []const u8,
) !void {
    const ip = try Io.net.IpAddress.parseLiteral(endpoint);
    var connection = try ip.connect(io, .{ .mode = .stream });
    defer connection.close(io);

    var write_buffer: [4096 * 2]u8 = undefined;
    var read_buffer: [4096 * 2]u8 = undefined;
    var stream_writer = connection.writer(io, &write_buffer);
    var stream_reader = connection.reader(io, &read_buffer);

    try run_manager(
        ModbusTransport,
        io,
        allocator,
        config,
        &stream_reader.interface,
        &stream_writer.interface,
    );
}

fn run_rtu(
    io: Io,
    allocator: std.mem.Allocator,
    config: Config,
    path: []const u8,
) !void {
    const open_options: Io.Dir.OpenFileOptions = .{ .mode = .read_write };
    var device = if (std.fs.path.isAbsolute(path))
        try Io.Dir.openFileAbsolute(io, path, open_options)
    else
        try Io.Dir.cwd().openFile(io, path, open_options);
    defer device.close(io);

    var write_buffer: [4096 * 2]u8 = undefined;
    var read_buffer: [4096 * 2]u8 = undefined;
    var device_writer = device.writerStreaming(io, &write_buffer);
    var device_reader = device.readerStreaming(io, &read_buffer);

    try run_manager(
        ModbusRTUTransport,
        io,
        allocator,
        config,
        &device_reader.interface,
        &device_writer.interface,
    );
}

fn run_manager(
    comptime ModbusTransport: type,
    io: Io,
    allocator: std.mem.Allocator,
    config: Config,
    reader: *Io.Reader,
    writer: *Io.Writer,
) !void {
    const ModbusClient = m_modbus.ModbusClient(ModbusTransport);
    const HamiltonArcManager = m_hamilton_arc.HamiltonArcManager(
        ModbusTransport,
        m_hamilton_arc.SimpleManagerStrategy,
    );

    var client: ModbusClient = undefined;
    try client.init(
        io,
        reader,
        writer,
    );
    defer client.deinit() catch |err| {
        std.log.warn("Modbus client deinit failed: {}", .{err});
    };

    var manager: HamiltonArcManager = .init(io, &client);

    var queues: QueueSet = undefined;
    queues.init();

    const manager_options: m_hamilton_arc.ManagerOptions = .{
        .probe_scan_range = config.common_config.probe_scan_range,
    };
    const strategy_options: HamiltonArcManager.StrategyOptions = .{
        .loop_delay = .fromMilliseconds(100),
        .missing_probe_scan_chunk_size = 1,
        .primary_measurement_interval = .fromSeconds(1),
        .secondary_measurement_interval = .fromSeconds(5),
        .rediscover_after_measurement_failures = 3,
    };
    assert(strategy_options.loop_delay.nanoseconds > 0);

    var subscribers: Subscribers = .init(io, allocator, config.subscriber_config);
    var manager_result_buffer: [1]ManagerResult = undefined;
    var manager_select: Io.Select(ManagerResult) = .init(io, manager_result_buffer[0..]);
    try manager_select.concurrent(
        .manager,
        HamiltonArcManager.manage,
        .{ &manager, manager_options, strategy_options, queues.manager_queues() },
    );
    defer cancel_manager_select(&manager_select);

    while (true) {
        const received = try queues.drain(io, &subscribers);
        try drain_manager_select(&manager_select);
        if (received) continue;

        try io.sleep(.fromMilliseconds(100), .awake);
    }
}

const Subscribers = struct {
    influx_subscriber: ?influx.Subscriber,
    redis_subscriber: ?redis.Subscriber,
    mqtt_subscriber: ?mqtt.Subscriber,

    fn init(io: Io, gpa: std.mem.Allocator, config: SubscriberConfig) Subscribers {
        return .{
            .influx_subscriber = if (config.influx_enabled)
                .init(io, gpa, config.influx_options)
            else
                null,
            .redis_subscriber = if (config.redis_enabled)
                .init(io, gpa, config.redis_options)
            else
                null,
            .mqtt_subscriber = if (config.mqtt_enabled)
                .init(io, gpa, config.mqtt_options)
            else
                null,
        };
    }

    fn publish_discovery(
        subscribers: *Subscribers,
        message: m_hamilton_arc.DiscoveryMessage,
    ) !void {
        if (subscribers.influx_subscriber) |*subscriber| {
            try subscriber.publish_discovery(message);
        }
        if (subscribers.redis_subscriber) |*subscriber| {
            try subscriber.publish_discovery(message);
        }
        if (subscribers.mqtt_subscriber) |*subscriber| {
            try subscriber.publish_discovery(message);
        }
        if (!subscribers.has_external_subscribers()) log_discovery(message);
    }

    fn publish_primary(
        subscribers: *Subscribers,
        changes: []const m_hamilton_arc.PrimaryMeasurementChange,
    ) !void {
        if (subscribers.influx_subscriber) |*subscriber| {
            try subscriber.publish_primary(changes);
        }
        if (subscribers.redis_subscriber) |*subscriber| {
            try subscriber.publish_primary(changes);
        }
        if (subscribers.mqtt_subscriber) |*subscriber| {
            try subscriber.publish_primary(changes);
        }
        if (!subscribers.has_external_subscribers()) {
            for (changes) |change| log_primary_change(change);
        }
    }

    fn publish_secondary(
        subscribers: *Subscribers,
        changes: []const m_hamilton_arc.SecondaryMeasurementChange,
    ) !void {
        if (subscribers.influx_subscriber) |*subscriber| {
            try subscriber.publish_secondary(changes);
        }
        if (subscribers.redis_subscriber) |*subscriber| {
            try subscriber.publish_secondary(changes);
        }
        if (subscribers.mqtt_subscriber) |*subscriber| {
            try subscriber.publish_secondary(changes);
        }
        if (!subscribers.has_external_subscribers()) {
            for (changes) |change| log_secondary_change(change);
        }
    }

    fn has_external_subscribers(subscribers: Subscribers) bool {
        return subscribers.influx_subscriber != null or
            subscribers.redis_subscriber != null or
            subscribers.mqtt_subscriber != null;
    }
};

const QueueSet = struct {
    discovery_buffer: [queue_capacity]m_hamilton_arc.DiscoveryMessage,
    primary_buffer: [queue_capacity]m_hamilton_arc.PrimaryMeasurementMessage,
    secondary_buffer: [queue_capacity]m_hamilton_arc.SecondaryMeasurementMessage,
    discovery_queue: Io.Queue(m_hamilton_arc.DiscoveryMessage),
    primary_queue: Io.Queue(m_hamilton_arc.PrimaryMeasurementMessage),
    secondary_queue: Io.Queue(m_hamilton_arc.SecondaryMeasurementMessage),

    fn init(queues: *QueueSet) void {
        queues.discovery_queue = .init(queues.discovery_buffer[0..]);
        queues.primary_queue = .init(queues.primary_buffer[0..]);
        queues.secondary_queue = .init(queues.secondary_buffer[0..]);

        assert(queues.discovery_queue.capacity() == queue_capacity);
        assert(queues.primary_queue.capacity() == queue_capacity);
        assert(queues.secondary_queue.capacity() == queue_capacity);
    }

    fn manager_queues(queues: *QueueSet) m_hamilton_arc.ManagerQueues {
        return .{
            .discovery_queue = &queues.discovery_queue,
            .primary_measurement_queue = &queues.primary_queue,
            .secondary_measurement_queue = &queues.secondary_queue,
        };
    }

    fn drain(queues: *QueueSet, io: Io, subscribers: *Subscribers) !bool {
        const discovery_received = try drain_discovery_queue(
            io,
            subscribers,
            &queues.discovery_queue,
        );
        const primary_received = try drain_primary_queue(
            io,
            subscribers,
            &queues.primary_queue,
        );
        const secondary_received = try drain_secondary_queue(
            io,
            subscribers,
            &queues.secondary_queue,
        );

        return discovery_received or primary_received or secondary_received;
    }
};

fn drain_manager_select(manager_select: *Io.Select(ManagerResult)) !void {
    var results: [1]ManagerResult = undefined;
    const result_count = manager_select.queue.get(
        manager_select.io,
        results[0..],
        0,
    ) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.Closed => return,
    };

    if (result_count == 0) return;
    assert(result_count == 1);

    switch (results[0]) {
        .manager => |result| {
            result catch |err| {
                std.log.err("Hamilton manager stopped: {}", .{err});
                return err;
            };

            std.log.err("Hamilton manager stopped unexpectedly", .{});
            return error.ManagerStopped;
        },
    }
}

fn cancel_manager_select(manager_select: *Io.Select(ManagerResult)) void {
    while (manager_select.cancel()) |result| {
        switch (result) {
            .manager => |manager_result| {
                manager_result catch |err| switch (err) {
                    error.Canceled => {},
                    else => std.log.warn("Hamilton manager cancellation failed: {}", .{err}),
                };
            },
        }
    }
}

fn drain_discovery_queue(
    io: Io,
    subscribers: *Subscribers,
    queue: *Io.Queue(m_hamilton_arc.DiscoveryMessage),
) !bool {
    var received = false;

    while (true) {
        var messages: [drain_batch_count]m_hamilton_arc.DiscoveryMessage = undefined;
        const message_count = queue_get(io, queue, messages[0..]) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
        };
        if (message_count == 0) break;

        received = true;
        for (messages[0..message_count]) |message| {
            try subscribers.publish_discovery(message);
        }
    }

    return received;
}

fn drain_primary_queue(
    io: Io,
    subscribers: *Subscribers,
    queue: *Io.Queue(m_hamilton_arc.PrimaryMeasurementMessage),
) !bool {
    var received = false;

    while (true) {
        var messages: [drain_batch_count]m_hamilton_arc.PrimaryMeasurementMessage = undefined;
        const message_count = queue_get(io, queue, messages[0..]) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
        };
        if (message_count == 0) break;

        received = true;
        for (messages[0..message_count]) |message| {
            const changes = message.changes[0..message.change_count];
            try subscribers.publish_primary(changes);
        }
    }

    return received;
}

fn drain_secondary_queue(
    io: Io,
    subscribers: *Subscribers,
    queue: *Io.Queue(m_hamilton_arc.SecondaryMeasurementMessage),
) !bool {
    var received = false;

    while (true) {
        var messages: [drain_batch_count]m_hamilton_arc.SecondaryMeasurementMessage = undefined;
        const message_count = queue_get(io, queue, messages[0..]) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
        };
        if (message_count == 0) break;

        received = true;
        for (messages[0..message_count]) |message| {
            const changes = message.changes[0..message.change_count];
            try subscribers.publish_secondary(changes);
        }
    }

    return received;
}

fn queue_get(
    io: Io,
    queue: anytype,
    messages: anytype,
) error{Canceled}!u32 {
    const message_count = queue.get(io, messages, 0) catch |err| switch (err) {
        error.Closed => return 0,
        error.Canceled => return error.Canceled,
    };

    assert(message_count <= messages.len);
    return @intCast(message_count);
}

fn log_discovery(message: m_hamilton_arc.DiscoveryMessage) void {
    switch (message.event) {
        .discovered => std.log.info("Probe discovered: unit {d}", .{message.unit_id}),
        .disconnected => std.log.warn("Probe disconnected: unit {d}", .{message.unit_id}),
    }
}

fn log_primary_change(change: m_hamilton_arc.PrimaryMeasurementChange) void {
    const measurement = change.measurement;

    std.log.info(
        "Primary changed: unit {d}, index {d}, value {d}, unit {any}, range {d}..{d}",
        .{
            change.unit_id,
            change.index,
            measurement.value,
            measurement.unit,
            measurement.range.min,
            measurement.range.max,
        },
    );
}

fn log_secondary_change(change: m_hamilton_arc.SecondaryMeasurementChange) void {
    const measurement = change.measurement;

    std.log.info(
        "Secondary changed: unit {d}, index {d}, value {d}, unit {any}, deviation {d}",
        .{
            change.unit_id,
            change.index,
            measurement.value,
            measurement.unit,
            measurement.standard_deviation,
        },
    );
}

fn print_usage() void {
    std.log.err(
        \\usage: ./subscribers (--tcp <host:port> | --rtu-over-tcp <host:port> | --rtu <path>) [subscriber options]
        \\
        \\example:
        \\  ./subscribers --tcp 127.0.0.1:10020 --redis 127.0.0.1:6379
        \\
        \\subscriber options:
        \\  --influx <host:port> [--influx-org <org>]
        \\                         [--influx-bucket <bucket>]
        \\                         [--influx-token <token>]
        \\  --redis <host:port>   [--redis-channel <channel>]
        \\  --mqtt <host:port>    [--mqtt-topic <topic>]
        \\                        [--mqtt-client-id <id>]
        \\  --first-unit-id <id>
        \\  --last-unit-id <id>
    ,
        .{},
    );
}
