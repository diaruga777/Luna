
// Runs a script in Vault's local shell and returns a malloc-owned JSON result.
char *lunashell_run(char *vault, char *request, int cancellation_fd);
// Returns a caller-owned bidirectional terminal descriptor, or -1 on error.
int lunashell_open(char *vault);
