# Spindle Setup Guide

This document outlines the Spindle CI/CD runner setup for alastor.

> **Note**: A second spindle previously ran on dippet (macOS) at
> `1.dippet.spindle.hogwarts.dev`. It was retired in July 2026 when spindle
> 1.16.0 added the Linux-only microvm engine and stopped building on darwin.

## Overview

- **alastor** (NixOS, aarch64-linux): `1.alastor.spindle.hogwarts.dev`

The spindle runs under the DID: `did:plc:abgthiqrd7tczkafjm4ennbo`

## Alastor Setup (NixOS)

### Configuration
The alastor spindle is configured using the official Tangled nixosModule:

- **Service**: `services.tangled.spindle`
- **Listen Address**: `127.0.0.1:6555`
- **Database**: `/var/lib/spindle/spindle.db` (default)
- **Logs**: `/var/log/spindle` (default)
- **Public URL**: `https://1.alastor.spindle.hogwarts.dev`

### Deployment
To deploy to alastor:

```bash
# From macOS (using deploy-rs)
deploy .#alastor --skip-checks

# Or via SSH
ssh alastor
cd ~/dots
sudo nixos-rebuild switch --flake .#alastor
```

### Reverse Proxy
Caddy is configured to proxy the spindle service with:
- TLS via Cloudflare DNS challenge
- HSTS headers
- Proxying from port 443 to local port 6555

### Monitoring
The spindle service (`tangled-spindle`) is included in the status monitoring dashboard at `alastor.hogwarts.channel`.

## Service Management

```bash
# Check status
sudo systemctl status tangled-spindle

# View logs
sudo journalctl -u tangled-spindle -f

# Restart
sudo systemctl restart tangled-spindle

# Stop
sudo systemctl stop tangled-spindle
```

## Testing

```bash
# Test alastor spindle
curl https://1.alastor.spindle.hogwarts.dev
```

## Adding Spindles to Repositories

To use this spindle for your repositories:

1. Go to your repository settings on Tangled
2. Navigate to the Spindles section
3. Add the spindle hostname:
   - `1.alastor.spindle.hogwarts.dev`

## Troubleshooting

### Docker not available
**Symptom**: Spindle fails to start containers

**Solution**: Docker is managed by NixOS, check `sudo systemctl status docker`

### Connection refused
**Symptom**: Cannot connect to spindle endpoint

**Solution**:
- Check if the service is running
- Verify firewall rules (port 443 should be open)

### Pipeline failures
**Symptom**: Pipelines fail to execute

**Solution**:
- Check spindle logs for errors
- Verify Docker is running and accessible
- Check disk space: `df -h`
- Verify Nixery is accessible: `curl https://nixery.tangled.sh`

### Database corruption
**Symptom**: Spindle fails to start with database errors

**Solution**:
- Backup the database (`/var/lib/spindle/spindle.db`)
- Delete and restart the service (will create fresh database)

## OpenBao Secrets (Optional)

If you want to use OpenBao for secrets management instead of the default SQLite backend, refer to the [Tangled Spindle documentation](https://docs.tangled.org/spindles.html#secrets-with-openbao) for setup instructions.

## References

- [Tangled Spindle Documentation](https://docs.tangled.org/spindles.html)
- [Spindle Self-hosting Guide](https://docs.tangled.org/spindles.html#self-hosting-guide)
- [Cloudflare Tunnel Documentation](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)
