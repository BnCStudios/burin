//! Entry of `run-app` and `test-app` for the file that -Dapp selects.
const std = @import("std");
const burin = @import("burin");
const application = @import("application");

const usage = "usage: zig build run-app -Dapp=APP.zig [-Dapp-assets=DIRECTORY]\n";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var options: burin.host.Options = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--check") and args.len == 2) return burin.host.check(application, init);
        if (!std.mem.eql(u8, args[i], "--assets") or i + 1 == args.len) {
            std.debug.print(usage, .{});
            return error.InvalidArgument;
        }
        i += 1;
        options.assets = args[i];
    }
    if (!burin.host.supported) return error.UnsupportedSystem;
    try burin.host.run(application, init, options);
}
