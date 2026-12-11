# Review guide

## Suggested order

1. [architecture.md](architecture.md): the stages and who runs what.
2. `pavo-byok-aws/customer-setup/pavo-byok.yaml`: the only thing you apply.
3. [permissions.md](permissions.md): the two roles, the two permission
   boundaries, RBAC and image admission.
4. [network-and-egress.md](network-and-egress.md): what your VPC talks to.
5. [data-handled.md](data-handled.md): encryption and secrets.
6. [inputs-contract.md](inputs-contract.md): every input and its source.
7. The code: `pavo-byok-aws/README.md` and `cell/`, then
   `terraform-omnistrate-aws/` from its `main.tf`, `variables.tf` and
   `README.md`, then `charts/`.

## Checklist

- [ ] The stack's two roles trust only the `Subject` Pavo sent you.
- [ ] Every IAM role stage 1 creates carries the cell boundary, and every
      `pavo-*`/`keda-*` role the instance role creates carries the workload
      boundary.
- [ ] No policy grants access to resources outside the deployment, except
      where the reason is documented.
- [ ] Data stores holding customer data are encrypted at rest, and you accept
      the key choice for each ([data-handled.md](data-handled.md)).
- [ ] The egress for your chosen posture and modes matches your policy.
- [ ] No admission controller checks image signatures; the control is the
      pin ([permissions.md](permissions.md#image-admission)).
- [ ] You accept what the Omnistrate-managed Terraform state contains
      ([data-handled.md](data-handled.md)).
- [ ] You accept the teardown behaviour (`terraform-omnistrate-aws/README.md`,
      "Teardown contract").

## Comparing snapshots

Each publish is one commit on `main`. Find the one you last reviewed, then:

```bash
git diff <reviewed-commit> main -- pavo-byok-aws/ charts/ terraform-omnistrate-aws/ pavo-cert-aws/
```

`PROVENANCE.json` in each snapshot names the private commit it came from and
the SHA-256 of every file.

## Recomputing a module hash

```bash
jq -r --arg m pavo-byok-aws \
  '.files | to_entries[] | select(.key | startswith($m + "/")) | "\(.key) \(.value | ltrimstr("sha256:"))"' \
  PROVENANCE.json | LC_ALL=C sort | sha256sum
```

The result should equal `.modules["pavo-byok-aws"].tree_sha256`. To check a
single file, compare `sha256sum <file>` with its entry under `files`.

## What this repository does and doesn't guarantee

Every Terraform, template, chart, policy and script file here is byte-for-byte
the file in Pavo's private repository at the snapshot's commit, except
`terraform-omnistrate-aws/customer-configuration.tf`, which is a marked
stand-in (listed under `generated` in `PROVENANCE.json`).

This copy is not signed, and nothing ties a running deployment to it.
Omnistrate applies the Terraform modules from Pavo's private repository at
apply time, the agent installs the charts as Pavo publishes them, and you apply
the stack Pavo sends you. Ask your Pavo contact which commit a deployment was
applied from.
