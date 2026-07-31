const std = @import("std");
const Io = std.Io;

const m_hamilton_arc = @import("m_hamilton_arc");

pub const TransportConfig = union(enum) {
    tcp: []const u8,
    rtu_over_tcp: []const u8,
    rtu: []const u8,
};

pub const Config = struct {
    transport: TransportConfig,
    probe_scan_range: m_hamilton_arc.ProbeScanOptions,
};

pub const ParseState = struct {
    transport: ?TransportConfig = null,
    probe_scan_range: m_hamilton_arc.ProbeScanOptions = .{
        .first_unit_id = 1,
        .last_unit_id = 10,
    },

    pub fn parse_arg(
        state: *ParseState,
        args: *std.process.Args.Iterator,
        argument: []const u8,
    ) !bool {
        if (std.mem.eql(u8, argument, "--tcp")) {
            try state.set_transport(.{ .tcp = try parse_endpoint(try next_arg(args)) });
        } else if (std.mem.eql(u8, argument, "--rtu-over-tcp")) {
            try state.set_transport(.{
                .rtu_over_tcp = try parse_endpoint(try next_arg(args)),
            });
        } else if (std.mem.eql(u8, argument, "--rtu")) {
            try state.set_transport(.{ .rtu = try next_arg(args) });
        } else if (std.mem.eql(u8, argument, "--first-unit-id")) {
            state.probe_scan_range.first_unit_id = try parse_unit_id(try next_arg(args));
        } else if (std.mem.eql(u8, argument, "--last-unit-id")) {
            state.probe_scan_range.last_unit_id = try parse_unit_id(try next_arg(args));
        } else {
            return false;
        }

        return true;
    }

    pub fn finish(state: ParseState) !Config {
        const transport = state.transport orelse return error.InvalidArguments;
        try state.probe_scan_range.validate();
        return .{
            .transport = transport,
            .probe_scan_range = state.probe_scan_range,
        };
    }

    fn set_transport(state: *ParseState, transport: TransportConfig) !void {
        if (state.transport != null) return error.InvalidArguments;
        state.transport = transport;
    }
};

pub fn next_arg(args: *std.process.Args.Iterator) ![]const u8 {
    return args.next() orelse error.InvalidArguments;
}

pub fn parse_endpoint(argument: []const u8) ![]const u8 {
    const address = try Io.net.IpAddress.parseLiteral(argument);
    if (address.getPort() == 0) return error.InvalidArguments;
    return argument;
}

fn parse_unit_id(argument: []const u8) !u8 {
    return std.fmt.parseInt(u8, argument, 10) catch return error.InvalidArguments;
}
