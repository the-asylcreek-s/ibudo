// Package fishshell holds what Ibudo runs in a fish shell it starts, locally or over SSH.
package fishshell

// Init is passed to fish with -C, so it runs after the user's config.fish.
//
// On resize the terminal either erases a marked prompt for the shell to draw again, or keeps it.
// Which one must match fish_handle_reflow, or the prompt disappears or eats earlier output. The
// server's terminal and the app's assume different defaults, so every prompt says it.
//
// fish 4 marks its prompt each time it draws it, so its own resize handling works. Older versions
// never mark it: they need it off, and the marks for the server to notice a new prompt and read
// the shell's directory.
const Init = `if string match -qr "^[0-3]\." -- $version
  set -q fish_handle_reflow; or set -g fish_handle_reflow 0
  function __ibudo_command_start --on-event fish_preexec; printf "\e]133;C\a"; end
  function __ibudo_command_end --on-event fish_postexec; printf "\e]133;D;%s\a" $status; end
end
function __ibudo_prompt_start --on-event fish_prompt
  if test "$fish_handle_reflow" = 1; printf "\e]133;A;redraw=1\a"; else; printf "\e]133;A;redraw=0\a"; end
end`
