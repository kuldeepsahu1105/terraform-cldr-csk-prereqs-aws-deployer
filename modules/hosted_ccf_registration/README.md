# Hosted CCF cloud credential registration

This provider-isolated module defines the shared hosted CCF integration boundary used by the AWS implementation. It is disabled unless `enabled = true`.

## Table of contents

- [Transport modes](#transport-modes)
- [Secret handling limitation](#secret-handling-limitation)

## Transport modes

- `manual` (default): validates all CCF, robot, credential, and AWS fields, creates no network request, and returns only non-secret handoff metadata.
- `external`: invokes an operator-supplied executable by absolute path. The module intentionally has no endpoint, authentication scheme, payload schema, or built-in HTTP client because no authoritative public contract is available.

```mermaid
flowchart TD
    Enabled{"Registration enabled?"} -->|no| Off["No registration resources"]
    Enabled -->|yes| Validate["Validate required inputs"]
    Validate --> Mode{"Transport mode"}
    Mode -->|manual| Handoff["Non-secret handoff metadata<br/>no network request"]
    Mode -->|external| Wrapper["Invoke approved absolute-path executable<br/>with environment variables"]
    Wrapper --> Transport["Executable implements verified transport"]
```

External transport is operator-supplied; the module does not define or guarantee
the hosted CCF API request. Sensitive inputs can still be stored in state in
either mode.

The external executable receives the following environment variables:

```text
CCF_URL
CCF_DOMAIN
CCF_ROBOT_ACCESS_KEY
CCF_ROBOT_SECRET_KEY
CCF_CREDENTIAL_NAME
CCF_AWS_ACCOUNT_ID
CCF_AWS_REGION
CCF_AWS_ACCESS_KEY_ID
CCF_AWS_SECRET_ACCESS_KEY
```

The wrapper passes no arguments, creates no credential or payload files, and emits no secret values. The supplied executable owns the verified product-specific transport and must preserve those guarantees.

## Secret handling limitation

Terraform versions used by this repository do not support ephemeral module inputs. Sensitive values are redacted from normal CLI output but can still be stored in Terraform state because they are ordinary sensitive variables and provisioner configuration. Use encrypted remote state with strict access controls, inject secrets through `TF_VAR_*` or an approved secret manager rather than committed `.tfvars`, rotate credentials after use, and prefer manual handoff when a reviewed external transport is unavailable.
