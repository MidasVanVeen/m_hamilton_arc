const std = @import("std");
const Io = std.Io;

const m_hamilton_arc = @import("m_hamilton_arc");

pub const Options = struct {
    endpoint: []const u8 = "127.0.0.1:6379",
    channel: []const u8 = "hamilton_arc",
};

pub const Subscriber = struct {
    io: Io,
    options: Options,

    pub fn init(io: Io, _: std.mem.Allocator, options: Options) Subscriber {
        return .{ .io = io, .options = options };
    }

    pub fn publish_discovery(
        subscriber: *Subscriber,
        message: m_hamilton_arc.DiscoveryMessage,
    ) !void {
        var payload_buffer: [256]u8 = undefined;
        var payload_writer = Io.Writer.fixed(&payload_buffer);

        try payload_writer.print(
            "{{\"kind\":\"discovery\",\"unit_id\":{},\"event\":\"{s}\"}}",
            .{ message.unit_id, @tagName(message.event) },
        );

        try subscriber.publish_payload(payload_writer.buffered());
    }

    pub fn publish_primary(
        subscriber: *Subscriber,
        changes: []const m_hamilton_arc.PrimaryMeasurementChange,
    ) !void {
        for (changes) |change| {
            var payload_buffer: [512]u8 = undefined;
            var payload_writer = Io.Writer.fixed(&payload_buffer);
            const measurement = change.measurement;

            try payload_writer.print(
                "{{\"kind\":\"primary\",\"unit_id\":{},\"index\":{}," ++
                    "\"value\":{d},\"unit\":\"{s}\",\"range_min\":{d}," ++
                    "\"range_max\":{d}}}",
                .{
                    change.unit_id,
                    change.index,
                    measurement.value,
                    @tagName(measurement.unit),
                    measurement.range.min,
                    measurement.range.max,
                },
            );

            try subscriber.publish_payload(payload_writer.buffered());
        }
    }

    pub fn publish_secondary(
        subscriber: *Subscriber,
        changes: []const m_hamilton_arc.SecondaryMeasurementChange,
    ) !void {
        for (changes) |change| {
            var payload_buffer: [512]u8 = undefined;
            var payload_writer = Io.Writer.fixed(&payload_buffer);
            const measurement = change.measurement;

            try payload_writer.print(
                "{{\"kind\":\"secondary\",\"unit_id\":{},\"index\":{}," ++
                    "\"value\":{d},\"unit\":\"{s}\",\"standard_deviation\":{d}}}",
                .{
                    change.unit_id,
                    change.index,
                    measurement.value,
                    @tagName(measurement.unit),
                    measurement.standard_deviation,
                },
            );

            try subscriber.publish_payload(payload_writer.buffered());
        }
    }

    fn publish_payload(subscriber: *Subscriber, payload: []const u8) !void {
        const address = try Io.net.IpAddress.parseLiteral(subscriber.options.endpoint);
        var connection = try address.connect(subscriber.io, .{ .mode = .stream });
        defer connection.close(subscriber.io);

        var write_buffer: [1024]u8 = undefined;
        var read_buffer: [256]u8 = undefined;
        var writer = connection.writer(subscriber.io, &write_buffer);
        var reader = connection.reader(subscriber.io, &read_buffer);

        try writer.interface.print(
            "*3\r\n$7\r\nPUBLISH\r\n${}\r\n{s}\r\n${}\r\n{s}\r\n",
            .{
                subscriber.options.channel.len,
                subscriber.options.channel,
                payload.len,
                payload,
            },
        );
        try writer.interface.flush();
        try expect_publish_response(&reader.interface);
    }
};

fn expect_publish_response(reader: *Io.Reader) !void {
    const prefix = try reader.takeByte();
    if (prefix != ':') return error.RedisPublishFailed;
    _ = try reader.discardDelimiterInclusive('\n');
}
