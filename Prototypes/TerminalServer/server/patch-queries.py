#!/usr/bin/env python3
"""Enable server-owned queries in the pinned Ghostty headless handler."""
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
path = root / 'src/terminal/stream_terminal.zig'
source = subprocess.check_output(['git', '-C', str(root), 'show', 'HEAD:src/terminal/stream_terminal.zig'], text=True)
marker = '// Ibudo prototype: server-owned terminal queries.'

def replace(old, new):
    global source
    if source.count(old) != 1:
        raise SystemExit(f'Pinned query patch anchor changed: {old[:80]}')
    source = source.replace(old, new, 1)

replace('const csi = @import("csi.zig");', 'const csi = @import("csi.zig");\nconst dcs = @import("dcs.zig");')
replace('    apc_handler: apc.Handler = .{},', '    apc_handler: apc.Handler = .{},\n    dcs_handler: dcs.Handler = .{},')
replace('        self.apc_handler.deinit();', '        self.apc_handler.deinit();\n        self.dcs_handler.deinit();')
replace('try self.colorOperation(value.op, &value.requests)', 'try self.colorOperation(value.op, &value.requests, value.terminator)')
replace('''            // No supported DCS commands have any terminal-modifying effects,
            // but they may in the future. For now we just ignore it.
            .dcs_hook,
            .dcs_put,
            .dcs_unhook,
            => {},''', '''            .dcs_hook => try self.dcsCommand(self.dcs_handler.hook(self.terminal.gpa(), value)),
            .dcs_put => try self.dcsCommand(self.dcs_handler.put(value)),
            .dcs_unhook => try self.dcsCommand(self.dcs_handler.unhook()),''')
# Keep Ghostty's attribute, cursor-style, and margin reporting exactly aligned
# with its app handler instead of maintaining a second SGR encoder.
upstream = (root / 'src/termio/stream_handler.zig').read_text()
start = upstream.index('                var response: [128]u8 = undefined;', upstream.index('            .decrqss => |decrqss| {'))
end = upstream.index('                const msg = try termio.Message.writeReq', start)
body = upstream[start:end].replace("stream", "response_stream")
methods = marker + '''
    fn dcsCommand(self: *Handler, command: ?dcs.Command) !void {
        var cmd = command orelse return;
        defer cmd.deinit();
        const write = self.effects.write_pty orelse return;
        switch (cmd) {
            .decrqss => |decrqss| {
''' + body + '''                response[response_stream.pos] = 0;
                write(self, response[0..response_stream.pos :0]);
            },
            .xtgettcap => |*request| {
                while (request.next()) |key| {
                    write(self, "\\x1bP0+r");
                    const terminated = try self.terminal.gpa().dupeZ(u8, key);
                    defer self.terminal.gpa().free(terminated);
                    write(self, terminated);
                    write(self, "\\x1b\\\\");
                }
            },
            .tmux => {},
        }
    }

'''
replace('    fn colorOperation(', '    ' + methods + '    fn colorOperation(')
replace('        requests: *const osc_color.List,\n', '        requests: *const osc_color.List,\n        terminator: @import("osc.zig").Terminator,\n')
replace('''                .query,
                .reset_special,
                => {},''', r'''                .query => |kind| report: {
                    const write = self.effects.write_pty orelse break :report;
                    const color = switch (kind) {
                        .palette => |i| self.terminal.colors.palette.current[i],
                        .dynamic => |dynamic| switch (dynamic) {
                            .foreground => self.terminal.colors.foreground.get() orelse break :report,
                            .background => self.terminal.colors.background.get() orelse break :report,
                            .cursor => self.terminal.colors.cursor.get() orelse
                                self.terminal.colors.foreground.get() orelse break :report,
                            else => break :report,
                        },
                        .special => break :report,
                    };
                    var buffer: [128]u8 = undefined;
                    var output = std.io.fixedBufferStream(&buffer);
                    const writer = output.writer();
                    switch (kind) {
                        .palette => |i| try writer.print("\x1b]4;{d};", .{i}),
                        .dynamic => |dynamic| try writer.print("\x1b]{d};", .{@intFromEnum(dynamic)}),
                        .special => unreachable,
                    }
                    try writer.print("rgb:{x:0>4}/{x:0>4}/{x:0>4}", .{
                        @as(u16, color.r) * 257,
                        @as(u16, color.g) * 257,
                        @as(u16, color.b) * 257,
                    });
                    try writer.writeAll(terminator.string());
                    buffer[output.pos] = 0;
                    write(self, buffer[0..output.pos :0]);
                },
                .reset_special => {},''')
# A reset follows future configuration defaults; copying today's default into
# an override would keep a stale cursor RGB after a live configuration reload.
old = '.cursor => self.terminal.colors.cursor.reset(),'
assert source.count(old) == 2
source = source.replace(old, '.cursor => self.terminal.colors.cursor.override = null,')
path.write_text(source)
