const std = @import("std");
const Io = std.Io;

const m_hamilton_arc = @import("m_hamilton_arc");

pub const Options = struct {
    endpoint: []const u8 = "127.0.0.1:8086",
    org: []const u8 = "hamilton",
    bucket: []const u8 = "arc",
    token: []const u8 = "",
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
        var line_buffer: [256]u8 = undefined;
        var line_writer = Io.Writer.fixed(&line_buffer);

        try line_writer.print(
            "hamilton_arc_discovery,unit_id={},event={s} value=1i",
            .{ message.unit_id, @tagName(message.event) },
        );

        try subscriber.publish_line(line_writer.buffered());
    }

    pub fn publish_primary(
        subscriber: *Subscriber,
        changes: []const m_hamilton_arc.PrimaryMeasurementChange,
    ) !void {
        for (changes) |change| {
            var line_buffer: [512]u8 = undefined;
            var line_writer = Io.Writer.fixed(&line_buffer);
            const measurement = change.measurement;

            try line_writer.print(
                "hamilton_arc_primary,unit_id={},index={},unit={s} " ++
                    "value={d},range_min={d},range_max={d}",
                .{
                    change.unit_id,
                    change.index,
                    @tagName(measurement.unit),
                    measurement.value,
                    measurement.range.min,
                    measurement.range.max,
                },
            );

            try subscriber.publish_line(line_writer.buffered());
        }
    }

    pub fn publish_secondary(
        subscriber: *Subscriber,
        changes: []const m_hamilton_arc.SecondaryMeasurementChange,
    ) !void {
        for (changes) |change| {
            var line_buffer: [512]u8 = undefined;
            var line_writer = Io.Writer.fixed(&line_buffer);
            const measurement = change.measurement;

            try line_writer.print(
                "hamilton_arc_secondary,unit_id={},index={},unit={s} " ++
                    "value={d},standard_deviation={d}",
                .{
                    change.unit_id,
                    change.index,
                    @tagName(measurement.unit),
                    measurement.value,
                    measurement.standard_deviation,
                },
            );

            try subscriber.publish_line(line_writer.buffered());
        }
    }

    fn publish_line(subscriber: *Subscriber, line: []const u8) !void {
        var body_buffer: [1024]u8 = undefined;
        var body_writer = Io.Writer.fixed(&body_buffer);
        try body_writer.print("{s}\n", .{line});

        const body = body_writer.buffered();
        const address = try Io.net.IpAddress.parseLiteral(subscriber.options.endpoint);
        var connection = try address.connect(subscriber.io, .{ .mode = .stream });
        defer connection.close(subscriber.io);

        var write_buffer: [2048]u8 = undefined;
        var read_buffer: [1024]u8 = undefined;
        var writer = connection.writer(subscriber.io, &write_buffer);
        var reader = connection.reader(subscriber.io, &read_buffer);

        try subscriber.write_request_headers(&writer.interface, body.len);
        try writer.interface.writeAll(body);
        try writer.interface.flush();
        try expect_http_success(&reader.interface);
    }

    fn write_request_headers(
        subscriber: *Subscriber,
        writer: *Io.Writer,
        content_length: usize,
    ) !void {
        try writer.print(
            "POST /api/v2/write?org={s}&bucket={s}&precision=ns HTTP/1.1\r\n" ++
                "Host: {s}\r\n" ++
                "User-Agent: subscribers\r\n" ++
                "Content-Type: text/plain; charset=utf-8\r\n" ++
                "Content-Length: {}\r\n" ++
                "Connection: close\r\n",
            .{
                subscriber.options.org,
                subscriber.options.bucket,
                subscriber.options.endpoint,
                content_length,
            },
        );
        if (subscriber.options.token.len > 0) {
            try writer.print("Authorization: Token {s}\r\n", .{subscriber.options.token});
        }
        try writer.writeAll("\r\n");
    }
};

fn expect_http_success(reader: *Io.Reader) !void {
    const status_line = try reader.takeDelimiterInclusive('\n');
    const http_11_success = std.mem.startsWith(u8, status_line, "HTTP/1.1 2");
    const http_10_success = std.mem.startsWith(u8, status_line, "HTTP/1.0 2");
    if (!http_11_success and !http_10_success) return error.InfluxWriteFailed;
}
