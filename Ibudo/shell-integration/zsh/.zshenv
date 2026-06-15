if [[ -n "${GHOSTTY_ZSH_ZDOTDIR+X}" ]]; then
    builtin export ZDOTDIR="$GHOSTTY_ZSH_ZDOTDIR"
    builtin unset GHOSTTY_ZSH_ZDOTDIR
else
    builtin unset ZDOTDIR
fi

{
    builtin typeset _ibudo_user_zshenv="${ZDOTDIR-$HOME}/.zshenv"
    [[ ! -r "$_ibudo_user_zshenv" ]] || builtin source -- "$_ibudo_user_zshenv"
} always {
    if [[ -o interactive ]]; then
        builtin typeset _ibudo_integration="${${(%):-%x}:A:h}/ghostty-integration"
        [[ -r "$_ibudo_integration" ]] && builtin source -- "$_ibudo_integration"
    fi
    builtin unset _ibudo_user_zshenv _ibudo_integration
}
