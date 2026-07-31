const std = @import("std");
const Io = std.Io;

const m_hamilton_arc = @import("m_hamilton_arc");

pub const Options = struct {
    endpoint: []const u8 = "127.0.0.1:1883",
    topic: []const u8 = "hamilton_arc",
    client_id: []const u8 = "hamilton-arc-subscribers",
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

        try write_connect(&writer.interface, subscriber.options.client_id);
        try writer.interface.flush();
        try expect_connack(&reader.interface);
        try write_publish(&writer.interface, subscriber.options.topic, payload);
        try writer.interface.flush();
    }
};

fn write_connect(writer: *Io.Writer, client_id: []const u8) !void {
    const remaining_length = 10 + 2 + client_id.len;

    try writer.writeByte(0x10);
    try write_remaining_length(writer, remaining_length);
    try write_string(writer, "MQTT");
    try writer.writeByte(4);
    try writer.writeByte(0x02);
    try writer.writeInt(u16, 30, .big);
    try write_string(writer, client_id);
}

fn expect_connack(reader: *Io.Reader) !void {
    var connack: [4]u8 = undefined;
    try reader.readSliceAll(&connack);
    if (!std.mem.eql(u8, &connack, &.{ 0x20, 0x02, 0x00, 0x00 })) {
        return error.MqttConnectFailed;
    }
}

fn write_publish(writer: *Io.Writer, topic: []const u8, payload: []const u8) !void {
    const remaining_length = 2 + topic.len + payload.len;

    try writer.writeByte(0x30);
    try write_remaining_length(writer, remaining_length);
    try write_string(writer, topic);
    try writer.writeAll(payload);
}

fn write_string(writer: *Io.Writer, value: []const u8) !void {
    if (value.len > std.math.maxInt(u16)) return error.MqttStringTooLong;
    try writer.writeInt(u16, @intCast(value.len), .big);
    try writer.writeAll(value);
}

fn write_remaining_length(writer: *Io.Writer, length: usize) !void {
    if (length > 268_435_455) return error.MqttPacketTooLarge;

    var value = length;
    while (true) {
        var encoded_byte: u8 = @intCast(value % 128);
        value /= 128;
        if (value > 0) encoded_byte |= 128;

        try writer.writeByte(encoded_byte);
        if (value == 0) break;
    }
}
