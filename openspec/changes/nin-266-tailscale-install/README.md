# NIN-266 Tailscale install and authentication handoff

This change installs/autostarts Tailscale and wires a secret-safe create-vm auth input. It deliberately does not implement the sibling Tailscale access policies.

Real authenticated success is a human-invoked acceptance gate because this cycle must not request or use an account key. The sole unchecked item in `tasks.md` records that gate. The OpenSpec change must not be archived before review.
