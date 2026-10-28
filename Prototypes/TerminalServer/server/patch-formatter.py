#!/usr/bin/env python3
"""Idempotent snapshot fixes for the pinned, build-local Ghostty source only."""
import pathlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1])

def upstream(relative):
    return subprocess.check_output(['git', '-C', str(root), 'show', 'HEAD:' + relative], text=True)

def replace(source, old, new):
    assert source.count(old) == 1, 'Pinned formatter source changed: ' + old[:80]
    return source.replace(old, new)

# Normal text exports keep their trimming behavior. Replay must advance through
# the blank bottom rows too, or history occupies the active viewport on restore.
path = 'src/terminal/formatter.zig'
source = upstream(path)
source = replace(source, '    trim: bool = true,', '    trim: bool = true,\n\n    replay_rows: bool = false,')
# Flush only at the end of the list, not at page boundaries.
end = '''        }
    }
};

/// Page formatter.'''
source = replace(source, end, '''        }
        if (self.opts.replay_rows and self.opts.emit == .vt) {
            if (page_state) |state| {
                // rows includes the separator after the last physical row.
                if (state.rows > 1) for (0..state.rows - 1) |_| {
                    try writer.writeAll("\\x1b[0m\\r\\n");
                };
            }
        }
    }
};

/// Page formatter.''')
(root / path).write_text(source)

path = 'src/terminal/c/formatter.zig'
source = upstream(path)
source = replace(source, '.terminal => |*t| t.format(&aw.writer) catch return .out_of_memory,', '''.terminal => |*t| {
            if (t.opts.emit == .vt) {
                replayTerminal(t.*, &aw.writer) catch return .out_of_memory;
            } else {
                t.format(&aw.writer) catch return .out_of_memory;
            }
        },''')
source += r'''

// The viewer starts at RIS. Reconstruct cells before restoring modes that alter
// printing, then restore cursor after tab stops and margins have moved it.
fn replayTerminal(original: formatterpkg.TerminalFormatter, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    var t = original;
    t.content = .none;
    t.extra = .none;
    t.extra.palette = original.extra.palette;
    try t.format(writer);

    var opts = original.opts;
    opts.replay_rows = true;
    opts.unwrap = true;
    if (original.terminal.screens.active_key == .alternate) {
        if (original.terminal.screens.get(.primary)) |primary| {
            var screen = formatterpkg.ScreenFormatter.init(primary, opts);
            try screen.format(writer);
            screen.extra = original.extra.screen;
            try replayCursor(screen, 0, 0, writer);
        }
        try writer.writeAll("\x1b[?1049h\x1b[0m\x1b(B\x0f");
    }
    var screen = formatterpkg.ScreenFormatter.init(original.terminal.screens.active, opts);
    try screen.format(writer);

    t.extra = .none;
    t.extra.tabstops = original.extra.tabstops;
    t.extra.keyboard = original.extra.keyboard;
    t.extra.pwd = original.extra.pwd;
    try t.format(writer);

    // Screen switching has already happened. Reissuing 1049 would clear it.
    const modes = @import("../modes.zig");
    if (original.extra.modes) {
        inline for (@typeInfo(modes.Mode).@"enum".fields) |field| {
            const mode: modes.Mode = @enumFromInt(field.value);
            switch (mode) {
                .alt_screen_legacy, .alt_screen, .alt_screen_save_cursor_clear_enter, .save_cursor => {},
                else => {
                    const current = original.terminal.modes.get(mode);
                    if (current != @field(original.terminal.modes.default, field.name)) {
                        const tag: modes.ModeTag = @bitCast(@intFromEnum(mode));
                        try writer.print("\x1b[{s}{d}{s}", .{ if (tag.ansi) "" else "?", tag.value, if (current) "h" else "l" });
                    }
                },
            }
        }
    }
    t.extra = .none;
    t.extra.scrolling_region = original.extra.scrolling_region;
    try t.format(writer);

    screen.extra = original.extra.screen;
    const region = original.terminal.scrolling_region;
    const origin = original.extra.modes and original.terminal.modes.get(.origin);
    try replayCursor(screen, if (origin) region.top else 0, if (origin) region.left else 0, writer);
    // RIS in the native renderer discards its configured cursor defaults.
    // Replay actual canonical shape/blink, including application overrides.
    if (original.extra.screen.cursor) {
        const shape: u8 = switch (original.terminal.screens.active.cursor.cursor_style) {
            .bar => 6,
            .underline => 4,
            .block, .block_hollow => 2,
        };
        const blink: u8 = if (original.terminal.modes.get(.cursor_blinking)) 1 else 0;
        try writer.print("\x1b[{d} q", .{shape - blink});
    }
}

fn replayCursor(original: formatterpkg.ScreenFormatter, top: u16, left: u16, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    var screen = original;
    if (screen.extra.cursor) {
        const cursor = &screen.screen.cursor;
        const y = cursor.y -| top;
        const cell_x = if (cursor.pending_wrap and cursor.page_cell.wide == .spacer_tail) cursor.x - 1 else cursor.x;
        const x = cell_x -| left;
        try writer.print("\x1b[{d};{d}H", .{ y + 1, x + 1 });
        if (cursor.pending_wrap) {
            // CUP clears the last-column flag. Reprint its existing cell to
            // recreate that flag, including a wide cell ending at the edge.
            var cell_opts = screen.opts;
            cell_opts.trim = false;
            var cell = formatterpkg.PageFormatter.init(&cursor.page_pin.node.data, cell_opts);
            cell.start_x = cell_x;
            cell.end_x = cursor.x;
            cell.start_y = cursor.page_pin.y;
            cell.end_y = cursor.page_pin.y;
            try cell.format(writer);
        }
    }
    screen.content = .none;
    screen.extra.cursor = false;
    try screen.format(writer);
}
'''
(root / path).write_text(source)
