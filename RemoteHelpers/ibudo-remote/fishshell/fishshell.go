// Package fishshell holds what Ibudo runs in a fish shell it starts, locally or over SSH.
package fishshell

// Init is passed to fish with -C, so it runs after the user's config.fish.
//
// On resize fish draws its prompt again, unless fish_handle_reflow is off. The terminal must erase
// the old one exactly when fish does, or the prompt disappears or eats earlier output. The server's
// terminal and the app's assume different defaults, so every prompt says it.
//
// fish 4 sends the other OSC 133 marks itself. Without them the server does not notice a new prompt
// in older versions, and the terminal takes a running command's output for the prompt.
const Init = `if not status test-feature mark-prompt 2>/dev/null
  function __ibudo_command_start --on-event fish_preexec; printf "\e]133;C\a"; end
  function __ibudo_command_end --on-event fish_postexec; printf "\e]133;D;%s\a" $status; end
end
function __ibudo_prompt_start --on-event fish_prompt
  if test "$fish_handle_reflow" = 1; printf "\e]133;A;redraw=1\a"; else; printf "\e]133;A;redraw=0\a"; end
end`
