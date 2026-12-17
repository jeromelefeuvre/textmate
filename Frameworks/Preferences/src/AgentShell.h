// The user's shell, as agents are started from it.
//
// Terminal agents run in an interactive login shell, so tools set up in
// .zshrc (nvm, volta, asdf) are found. Agents that talk over a pipe (ACP)
// and the install checks cannot use an interactive shell, whose rc files
// may print to stdout; they run in a login shell given the PATH an
// interactive login shell ends up with, read once.

NSString* AgentShellPath (); // $SHELL, else /bin/zsh

// The process environment with PATH taken from an interactive login shell.
// The first call runs that shell (up to a few seconds) and may block: call
// it off the main thread first (AgentWarmShellEnvironment) when possible.
NSDictionary<NSString*, NSString*>* AgentShellEnvironment ();
void AgentWarmShellEnvironment ();

// Where the PATH is in the output of the shell that prints it. Exposed for tests.
NSString* AgentShellPathFromOutput (NSString* output);
