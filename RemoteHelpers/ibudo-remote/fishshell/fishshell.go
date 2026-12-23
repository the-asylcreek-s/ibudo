// Package fishshell holds what Ibudo runs in a fish shell it starts, locally or over SSH.
package fishshell

// Init is passed to fish with -C, so it runs after the user's config.fish.
//
// fish 4 marks its prompt with OSC 133 each time it draws it, and draws it again on resize unless
// fish_handle_reflow is off. The terminal must erase the old one exactly when fish does, or the
// prompt disappears or eats earlier output. The server's terminal and the app's assume different
// defaults, so every prompt says it.
//
// fish 3, and fish 4 with that feature off, need marks for the server to notice a new prompt. They
// must not ask for the erase: fish does not mark a prompt it draws again after printing an error or
// a job message, so that text would be erased as part of the prompt.
// The setting outlives the prompt, so a command turns the erase back on: a shell started from fish
// that marks its own prompt relies on it.
const Init = `if string match -qr "^[0-3]\." -- $version; or begin; status test-feature mark-prompt 2>/dev/null; test $status = 1; end
  function __ibudo_prompt_start --on-event fish_prompt; printf "\e]133;A;redraw=0\a"; end
  function __ibudo_command_start --on-event fish_preexec; printf "\e]133;A;redraw=1\a\e]133;C\a"; end
  function __ibudo_command_end --on-event fish_postexec; printf "\e]133;D;%s\a" $status; end
else
  function __ibudo_prompt_start --on-event fish_prompt
    if test "$fish_handle_reflow" = 1; printf "\e]133;A;redraw=1\a"; else; printf "\e]133;A;redraw=0\a"; end
  end
end`
