# templates/workflows

`bin/install-workflows.sh` copies every `*.yml` / `*.yaml` file in this
directory into each configured repo's `.github/workflows/`, commits and pushes.
It ships empty on purpose: the workflows are yours, not the kit's.

Put the workflows you want rolled out across your repos here, then run:

```bash
bin/install-workflows.sh --dry-run   # see what would change
bin/install-workflows.sh             # commit and push
```

Start from [`examples/workflows/`](../../examples/workflows/), which shows how a
workflow targets the droplet's self-hosted runners.

**These files are the source of truth** for the copies in the target repos:
edit them here and rerun the installer, never edit the installed copies.
