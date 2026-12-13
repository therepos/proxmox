#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Google". Not run directly.
# Name: Hermes Help
# Purpose: The one help layout every Hermes chat command shows when sent on its own.
# =============================================================================
# Usage:
#   usage("gtasks", "<action> <item>", ["add", "list", "done"])   help text: header, Usage, List, Reference
# =============================================================================

README = "https://github.com/therepos/proxmox/blob/main/docs/setup-hermes.md#commands"
HEADER = "📖"  # the emoji of Hermes' own /help


def usage(command, args, actions):
    """Help text for /<command>: its name, the words after it, and one line per action."""
    return "\n".join([f"{HEADER} **Command /{command}**", "",
                      "**Usage**:", f"/{command} {args}", "",
                      "**List**:", *(f"/{command} {a}" for a in actions), "",
                      "**Reference**:", f"Refer to [GitHub readme]({README}) for details."])


if __name__ == "__main__":
    import sys
    sys.exit("hermes-help is a module for hermes-google and hermes-tasks; it has no commands.")
