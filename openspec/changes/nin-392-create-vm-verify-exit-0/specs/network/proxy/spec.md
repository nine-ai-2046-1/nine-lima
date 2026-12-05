# Spec Delta

## MODIFIED Requirements

### Requirement: Direct network when no port is specified

When the marker reports `absent` (no `--proxy` flag), the guest SHALL use direct network for all outbound traffic and MUST NOT retain any stale proxy configuration from a previous state. lima-cli MUST tear down its own held tunnel and SSRF relay. A listener on `127.0.0.1:7891` that is not lima-cli's relay MUST NOT be treated as an incomplete lima-cli proxy path, and lima-cli MUST NOT terminate that foreign process.

#### Scenario: no flag — clean direct state
- **WHEN** `create-vm` runs without `--proxy` and provisioning completes
- **THEN** `curl` from the guest reaches the internet directly (HTTP 200)
- **AND** no apt proxy configuration file exists in `/etc/apt/apt.conf.d`
- **AND** no proxy environment variables are set in new login shells
- **AND** lima-cli's SSRF relay and tunnel are not running
- **AND** `verify-vm` reports the proxy path complete for this direct VM

#### Scenario: marker absent while a foreign 7891 listener exists
- **WHEN** the marker is `absent` and some non-lima-cli process listens on `127.0.0.1:7891`
- **THEN** `verify-vm` does not fail the proxy path as an incomplete lima-cli relay solely because that port is in use
- **AND** lima-cli does not terminate that foreign process

#### Scenario: leftover lima-cli relay is still a failure
- **WHEN** the marker is `absent` and lima-cli's own SSRF relay or tunnel is still present
- **THEN** `proxy.sh ensure` or the create/start path tears that relay and tunnel down
- **AND** if they still remain, `verify-vm` fails the proxy path as incomplete
