# OCI ARM Instance Auto-Provisioner

Automates the creation of an ARM64 Ampere instance on Oracle Cloud Infrastructure (OCI) Free Tier. Retries automatically via cron until capacity becomes available — solving the infamous "Out of host capacity" problem.

## How It Works

A bash script runs every 5 minutes via cron:

1. Checks if the instance already exists (RUNNING or PROVISIONING)
2. If not found, auto-discovers the availability domain, default VCN, subnet, and Ubuntu ARM64 image
3. Attempts to launch the instance
4. On "Out of capacity" — exits cleanly and retries next cycle
5. On success — logs the public IP and sends a desktop notification

## Prerequisites

- **OCI CLI** installed and configured ([install guide](https://docs.oracle.com/en-us/iaas/Content/API/SDKDocs/cliinstall.htm))
- **jq** — `sudo apt-get install jq`
- **notify-send** (libnotify) — `sudo apt-get install libnotify-bin`
- An OCI account with Free Tier access and an API signing key uploaded

## Setup

### 1. Configure OCI CLI

If you haven't already, run:

```bash
oci setup config
```

This creates `~/.oci/config` with your tenancy, user, region, and API key path. Verify it works:

```bash
oci iam availability-domain list --profile "YOUR_PROFILE_NAME"
```

### 2. Create the .env file

Copy the example and fill in your values:

```bash
cp provision/.env.example provision/.env
```

Edit `provision/.env`:

```bash
COMPARTMENT_ID="ocid1.tenancy.oc1..your-tenancy-ocid"
REGION="your-region"
INSTANCE_NAME="SRV1_Android_App"
SHAPE="VM.Standard.A1.Flex"
OCPUS=1
MEMORY_IN_GBS=6
BOOT_VOLUME_SIZE_IN_GBS=50
IMAGE_OS="Canonical Ubuntu"
IMAGE_OS_VERSION="24.04 Minimal aarch64"
SSH_PUBLIC_KEY="ssh-rsa AAAA...your-public-key"
OCI_PROFILE="YOUR_PROFILE_NAME"
```

| Variable | Description |
|----------|-------------|
| `COMPARTMENT_ID` | Your tenancy OCID (root compartment) or a specific compartment OCID |
| `REGION` | OCI region identifier (e.g., `sa-vinhedo-1`, `us-ashburn-1`) |
| `INSTANCE_NAME` | Display name for the instance |
| `SHAPE` | Instance shape (`VM.Standard.A1.Flex` for ARM) |
| `OCPUS` | Number of ARM OCPUs (1-4 on Free Tier) |
| `MEMORY_IN_GBS` | RAM in GB (up to 24 GB on Free Tier, 6 GB per OCPU) |
| `BOOT_VOLUME_SIZE_IN_GBS` | Boot volume size in GB |
| `IMAGE_OS` / `IMAGE_OS_VERSION` | OS image to use |
| `SSH_PUBLIC_KEY` | Your SSH public key for instance access |
| `OCI_PROFILE` | Profile name from `~/.oci/config` |

### 3. Test the script manually

```bash
bash provision/provision.sh
cat provision/provision.log
```

Expected output in the log:
- If capacity is available: `SUCCESS: Instance 'SRV1_Android_App' created!`
- If not: `Out of capacity. Will retry next cron cycle.`

### 4. Install the cron job

```bash
(crontab -l 2>/dev/null | grep -v 'provision.sh'; \
 echo "*/5 * * * * $(pwd)/provision/provision.sh") | crontab -
```

Verify:

```bash
crontab -l | grep provision
```

## Monitoring

```bash
# Watch the log in real time
tail -f provision/provision.log

# Check last few entries
tail -10 provision/provision.log
```

## After the Instance Is Created

Once you get the desktop notification (or see `SUCCESS` in the log):

1. Remove the cron job:

```bash
crontab -l | grep -v 'provision.sh' | crontab -
```

2. SSH into your new instance:

```bash
ssh ubuntu@<PUBLIC_IP>
```

## Project Structure

```
provision/
├── provision.sh      # Main script (check + discover + launch + notify)
├── .env              # Configuration (not committed)
├── .env.example      # Template for .env
├── .gitignore        # Protects .env and provision.log
└── provision.log     # Runtime log (created automatically)
docs/
└── plans/            # Design and implementation documents
```

## Instance Specs (Default)

| Parameter | Value |
|-----------|-------|
| Shape | VM.Standard.A1.Flex (ARM) |
| OCPUs | 1 |
| Memory | 6 GB |
| Boot Volume | 50 GB |
| Image | Ubuntu 24.04 Minimal aarch64 |
| Network | Default VCN + public subnet |
| Public IP | Yes |
