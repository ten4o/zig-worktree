const builtin = @import("builtin");

const platform = switch (builtin.target.os.tag) {
    .windows => @import("platform/windows.zig"),
    .freebsd, .openbsd, .netbsd, .linux, .macos => @import("platform/posix.zig"),
    else => {
        @compileError("Platform is not supported!");
    },
};

pub const TermAttr = platform.TermAttr;

pub const constants = platform.constants;

pub const uncookStdout = platform.uncookStdout;
pub const uncookStdin = platform.uncookStdin;
pub const restoreStdout = platform.restoreStdout;
pub const restoreStdin = platform.restoreStdin;
