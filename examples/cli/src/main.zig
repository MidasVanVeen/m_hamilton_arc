const std = @import("std");
const Io = std.Io;

const common = @import("examples_common");
const m_hamilton_arc = @import("m_hamilton_arc");
const m_modbus = m_hamilton_arc.m_modbus;

const ModbusRTUTransport = m_modbus.TimedModbusRTU(2_000, 30);
const ModbusTCPTransport = m_modbus.TimedModbusTCP(2_000, 8, 4, 30);

const RenderResult = union(enum) {
    manager: anyerror!void,
    renderer: anyerror!void,
};

pub fn main(process: std.process.Init) !void {
    const io = process.io;
    const allocator = process.gpa;

    try run(io, allocator, process.minimal.args);
}

pub fn run(
    io: Io,
    allocator: std.mem.Allocator,
    process_args: std.process.Args,
) !void {
    var args = try std.process.Args.Iterator.initAllocator(
        process_args,
        allocator,
    );
    defer args.deinit();

    const config = parse_args(&args) catch |err| {
        print_usage();
        return err;
    };

    switch (config.transport) {
        .tcp => |endpoint| try run_tcp_transport(
            ModbusTCPTransport,
            io,
            allocator,
            config,
            endpoint,
        ),
        .rtu_over_tcp => |endpoint| try run_tcp_transport(
            ModbusRTUTransport,
            io,
            allocator,
            config,
            endpoint,
        ),
        .rtu => |path| try run_rtu(io, allocator, config, path),
    }
}

fn parse_args(args: *std.process.Args.Iterator) !common.Config {
    var common_parse: common.ParseState = .{};

    _ = args.skip();
    while (args.next()) |argument| {
        if (try common_parse.parse_arg(args, argument)) continue;
        return error.InvalidArguments;
    }

    return try common_parse.finish();
}

fn run_tcp_transport(
    comptime ModbusTransport: type,
    io: Io,
    allocator: std.mem.Allocator,
    config: common.Config,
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
    config: common.Config,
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
    _: std.mem.Allocator,
    config: common.Config,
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
    const manager_options: m_hamilton_arc.ManagerOptions = .{
        .probe_scan_range = config.probe_scan_range,
    };
    const strategy_options: HamiltonArcManager.StrategyOptions = .{
        .loop_delay = .fromMilliseconds(100),
        .missing_probe_scan_chunk_size = 1,
        .primary_measurement_interval = .fromSeconds(1),
        .secondary_measurement_interval = .fromSeconds(5),
        .rediscover_after_measurement_failures = 3,
    };

    var render_result_buffer: [2]RenderResult = undefined;
    var render_select: Io.Select(RenderResult) = .init(io, render_result_buffer[0..]);
    try render_select.concurrent(
        .manager,
        HamiltonArcManager.manage,
        .{ &manager, manager_options, strategy_options, .{} },
    );
    try render_select.concurrent(
        .renderer,
        RenderProbeStoreLoop(ModbusTransport).run,
        .{ io, &manager },
    );
    defer cancel_render_select(&render_select);

    const result = try render_select.await();
    switch (result) {
        .manager => |manager_result| {
            manager_result catch |err| {
                std.log.err("Hamilton manager stopped: {}", .{err});
                return err;
            };
            return error.ManagerStopped;
        },
        .renderer => |renderer_result| {
            renderer_result catch |err| {
                std.log.err("Probe-store renderer stopped: {}", .{err});
                return err;
            };
            return error.RendererStopped;
        },
    }
}

fn cancel_render_select(render_select: *Io.Select(RenderResult)) void {
    while (render_select.cancel()) |result| {
        switch (result) {
            .manager => |manager_result| {
                manager_result catch |err| switch (err) {
                    error.Canceled => {},
                    else => std.log.warn("Hamilton manager cancellation failed: {}", .{err}),
                };
            },
            .renderer => |renderer_result| {
                renderer_result catch |err| switch (err) {
                    error.Canceled => {},
                    else => std.log.warn("Renderer cancellation failed: {}", .{err}),
                };
            },
        }
    }
}

fn RenderProbeStoreLoop(comptime ModbusTransport: type) type {
    const HamiltonArcManager = m_hamilton_arc.HamiltonArcManager(
        ModbusTransport,
        m_hamilton_arc.SimpleManagerStrategy,
    );

    return struct {
        fn run(io: Io, manager: *HamiltonArcManager) !void {
            var stdout_buffer: [4096 * 8]u8 = undefined;
            var stdout_file = Io.File.stdout();
            var stdout_writer = stdout_file.writerStreaming(io, &stdout_buffer);

            var generation: u64 = 0;
            {
                var guard = manager.lock_probe_store();
                defer guard.unlock();

                generation = guard.generation;
                try render_probe_store(&stdout_writer.interface, guard.store, generation);
                try stdout_writer.interface.flush();
            }

            while (true) {
                {
                    var guard = try manager.wait_for_probe_store_change(generation);
                    defer guard.unlock();

                    generation = guard.generation;
                    try render_probe_store(&stdout_writer.interface, guard.store, generation);
                    try stdout_writer.interface.flush();
                }
            }
        }
    };
}

fn render_probe_store(
    writer: *Io.Writer,
    store: *const m_hamilton_arc.HamiltonArcProbeStore,
    generation: u64,
) !void {
    try writer.writeAll("\x1b[2J\x1b[H");
    try writer.print("Hamilton ARC probes, generation {}\n\n", .{generation});

    var probe_iterator = store.iterator();
    var probe_count: u32 = 0;
    while (probe_iterator.next()) |probe| {
        probe_count += 1;
        try render_probe(writer, probe);
    }

    if (probe_count == 0) {
        try writer.writeAll("no probes detected\n");
    }
}

fn render_probe(writer: *Io.Writer, probe: *const m_hamilton_arc.ProbeData) !void {
    const sensor = probe.sensor_identification;

    try writer.print("unit {d}\n", .{probe.unit_id});
    try writer.print("  ref: {s}\n", .{sensor_text(&sensor.sensor_ref)});
    try writer.print("  name: {s}\n", .{sensor_text(&sensor.sensor_name)});
    try writer.print("  lot: {s}\n", .{sensor_text(&sensor.sensor_lot)});
    try writer.print("  lot date: {s}\n", .{sensor_text(&sensor.sensor_lot_date)});
    try writer.print("  serial: {s}\n", .{sensor_text(&sensor.sensor_sn)});
    try writer.print("  manufacturer part 1: {s}\n", .{sensor_text(&sensor.manufacturer_part_1)});
    try writer.print("  manufacturer part 2: {s}\n", .{sensor_text(&sensor.manufacturer_part_2)});
    try writer.print("  type: {s}\n", .{sensor_text(&sensor.sensor_type)});
    try writer.print("  power supply: {s}\n", .{sensor_text(&sensor.power_supply)});
    try writer.print("  pressure range: {s}\n", .{sensor_text(&sensor.pressure_range)});
    try writer.print("  sensor id: {s}\n", .{sensor_text(&sensor.sensor_id)});
    try writer.print("  a length: {s}\n", .{sensor_text(&sensor.a_length)});
    try writer.print("  electrical connection: {s}\n", .{
        sensor_text(&sensor.electrical_connection),
    });
    try writer.print("  process connection: {s}\n", .{
        sensor_text(&sensor.process_connection),
    });
    try writer.print("  sensing material: {s}\n", .{sensor_text(&sensor.sensing_material)});
    try writer.print("  available channels: 0x{x:0>8}\n", .{probe.available_channels.value});

    try render_primary_measurements(writer, probe);
    try render_secondary_measurements(writer, probe);
    try writer.writeByte('\n');
}

fn render_primary_measurements(
    writer: *Io.Writer,
    probe: *const m_hamilton_arc.ProbeData,
) !void {
    var indices: [6]u3 = undefined;
    const count = probe.available_channels.pmc_array_of_indices(&indices);

    try writer.writeAll("  primary measurements:\n");
    if (count == 0) {
        try writer.writeAll("    none\n");
        return;
    }

    for (indices[0..count]) |index| {
        const measurement = probe.pmc_measurements[index];
        try writer.print(
            "    {d}: {s}, value={d}, unit={s}, range={d}..{d}, available_units=",
            .{
                index,
                sensor_text(&probe.pmc_descriptions[index]),
                measurement.value,
                @tagName(measurement.unit),
                measurement.range.min,
                measurement.range.max,
            },
        );
        try render_available_units(writer, probe.pmc_available_units[index]);
        try writer.writeByte('\n');
    }
}

fn render_secondary_measurements(
    writer: *Io.Writer,
    probe: *const m_hamilton_arc.ProbeData,
) !void {
    var indices: [16]u4 = undefined;
    const count = probe.available_channels.smc_array_of_indices(&indices);

    try writer.writeAll("  secondary measurements:\n");
    if (count == 0) {
        try writer.writeAll("    none\n");
        return;
    }

    for (indices[0..count]) |index| {
        const measurement = probe.smc_measurements[index];
        try writer.print(
            "    {d}: {s}, value={d}, unit={s}, standard_deviation={d}\n",
            .{
                index,
                sensor_text(&probe.smc_descriptions[index]),
                measurement.value,
                @tagName(measurement.unit),
                measurement.standard_deviation,
            },
        );
    }
}

fn render_available_units(
    writer: *Io.Writer,
    units: m_hamilton_arc.types.AvailablePhysicalUnits,
) !void {
    var unit_buffer: [32]m_hamilton_arc.types.HamiltonArcUnit = undefined;
    const unit_count = units.array_of_units(&unit_buffer);

    if (unit_count == 0) {
        try writer.writeAll("none");
        return;
    }

    for (unit_buffer[0..unit_count], 0..) |unit, index| {
        if (index > 0) try writer.writeAll(",");
        try writer.writeAll(@tagName(unit));
    }
}

fn sensor_text(bytes: *const [16]u8) []const u8 {
    return std.mem.trim(u8, bytes[0..], "\x00 ");
}

fn print_usage() void {
    std.log.err(
        \\usage: ./cli (--tcp <host:port> | --rtu-over-tcp <host:port> | --rtu <path>) [options]
        \\
        \\example:
        \\  ./cli --tcp 127.0.0.1:10020
        \\
        \\options:
        \\  --first-unit-id <id>
        \\  --last-unit-id <id>
    ,
        .{},
    );
}
