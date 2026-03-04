#!/bin/bash
set -euo pipefail

# Ensure OCI CLI and jq are in PATH (needed for cron)
export PATH="${HOME}/bin:/usr/local/bin:/usr/bin:/bin:${PATH}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SCRIPT_DIR}/provision.log"

log() {
    printf "[%s] %s\n" "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "${LOG_FILE}"
}

# Load configuration
if [[ ! -f "${SCRIPT_DIR}/.env" ]]; then
    log "ERROR: .env file not found at ${SCRIPT_DIR}/.env"
    exit 1
fi
source "${SCRIPT_DIR}/.env"

# Validate required variables
for var in COMPARTMENT_ID REGION INSTANCE_NAME SHAPE OCPUS MEMORY_IN_GBS SSH_PUBLIC_KEY OCI_PROFILE; do
    if [[ -z "${!var:-}" ]]; then
        log "ERROR: Required variable ${var} is not set in .env"
        exit 1
    fi
done

# Export OCI CLI suppress permissions warning
export OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING=True

# Check if instance already exists (RUNNING or PROVISIONING)
log "Checking if instance '${INSTANCE_NAME}' exists..."

EXISTING=$(oci compute instance list \
    --compartment-id "${COMPARTMENT_ID}" \
    --display-name "${INSTANCE_NAME}" \
    --lifecycle-state RUNNING \
    --profile "${OCI_PROFILE}" \
    --query "data[0].id" \
    --raw-output 2>/dev/null || true)

if [[ -z "${EXISTING}" || "${EXISTING}" == "null" ]]; then
    EXISTING=$(oci compute instance list \
        --compartment-id "${COMPARTMENT_ID}" \
        --display-name "${INSTANCE_NAME}" \
        --lifecycle-state PROVISIONING \
        --profile "${OCI_PROFILE}" \
        --query "data[0].id" \
        --raw-output 2>/dev/null || true)
fi

if [[ -n "${EXISTING}" && "${EXISTING}" != "null" ]]; then
    log "Instance '${INSTANCE_NAME}' already exists (${EXISTING}). Nothing to do."
    exit 0
fi

log "Instance '${INSTANCE_NAME}' not found. Proceeding with creation..."

# Discover availability domain
log "Discovering availability domain..."
AD_NAME=$(oci iam availability-domain list \
    --compartment-id "${COMPARTMENT_ID}" \
    --profile "${OCI_PROFILE}" \
    --query "data[0].name" \
    --raw-output)

if [[ -z "${AD_NAME}" || "${AD_NAME}" == "null" ]]; then
    log "ERROR: Could not discover availability domain"
    exit 1
fi
log "Using availability domain: ${AD_NAME}"

# Discover default VCN
log "Discovering default VCN..."
VCN_ID=$(oci network vcn list \
    --compartment-id "${COMPARTMENT_ID}" \
    --profile "${OCI_PROFILE}" \
    --query "data[0].id" \
    --raw-output)

if [[ -z "${VCN_ID}" || "${VCN_ID}" == "null" ]]; then
    log "ERROR: Could not discover VCN"
    exit 1
fi
log "Using VCN: ${VCN_ID}"

# Discover public subnet (first subnet in the VCN)
log "Discovering public subnet..."
SUBNET_ID=$(oci network subnet list \
    --compartment-id "${COMPARTMENT_ID}" \
    --vcn-id "${VCN_ID}" \
    --profile "${OCI_PROFILE}" \
    --query "data[0].id" \
    --raw-output)

if [[ -z "${SUBNET_ID}" || "${SUBNET_ID}" == "null" ]]; then
    log "ERROR: Could not discover subnet"
    exit 1
fi
log "Using subnet: ${SUBNET_ID}"

# Discover latest Ubuntu ARM64 image
log "Discovering Ubuntu ARM64 image..."
IMAGE_ID=$(oci compute image list \
    --compartment-id "${COMPARTMENT_ID}" \
    --operating-system "${IMAGE_OS}" \
    --operating-system-version "${IMAGE_OS_VERSION}" \
    --shape "${SHAPE}" \
    --profile "${OCI_PROFILE}" \
    --query "data[0].id" \
    --raw-output)

if [[ -z "${IMAGE_ID}" || "${IMAGE_ID}" == "null" ]]; then
    log "ERROR: Could not discover Ubuntu ARM64 image"
    exit 1
fi
log "Using image: ${IMAGE_ID}"

# Launch instance
log "Attempting to launch instance '${INSTANCE_NAME}'..."

LAUNCH_RESULT=$(oci compute instance launch \
    --compartment-id "${COMPARTMENT_ID}" \
    --availability-domain "${AD_NAME}" \
    --shape "${SHAPE}" \
    --shape-config "{\"ocpus\": ${OCPUS}, \"memoryInGBs\": ${MEMORY_IN_GBS}}" \
    --display-name "${INSTANCE_NAME}" \
    --image-id "${IMAGE_ID}" \
    --subnet-id "${SUBNET_ID}" \
    --assign-public-ip true \
    --boot-volume-size-in-gbs "${BOOT_VOLUME_SIZE_IN_GBS}" \
    --ssh-authorized-keys-file /dev/stdin \
    --profile "${OCI_PROFILE}" \
    --wait-for-state RUNNING \
    --wait-interval-seconds 30 \
    --max-wait-seconds 600 \
    <<< "${SSH_PUBLIC_KEY}" 2>&1) || {
    EXITCODE=$?
    if printf '%s' "${LAUNCH_RESULT}" | grep -qi "out of.*capacity\|out of host capacity\|InternalError\|LimitExceeded"; then
        log "Out of capacity. Will retry next cron cycle."
        exit 0
    fi
    log "ERROR: Instance launch failed (exit ${EXITCODE}): ${LAUNCH_RESULT}"
    exit 1
}

# Extract instance details
INSTANCE_ID=$(printf '%s' "${LAUNCH_RESULT}" | jq -r '.data.id // empty')
PUBLIC_IP=$(printf '%s' "${LAUNCH_RESULT}" | jq -r '.data."public-ip" // empty')

if [[ -z "${PUBLIC_IP}" ]]; then
    # Sometimes public IP is not immediately in launch output; fetch VNIC
    PUBLIC_IP=$(oci compute instance list-vnics \
        --instance-id "${INSTANCE_ID}" \
        --profile "${OCI_PROFILE}" \
        --query "data[0].\"public-ip\"" \
        --raw-output 2>/dev/null || echo "unknown")
fi

log "SUCCESS: Instance '${INSTANCE_NAME}' created! ID: ${INSTANCE_ID}, Public IP: ${PUBLIC_IP}"

# Desktop notification
DISPLAY=:0 DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus" \
    notify-send -u critical "OCI Instance Created!" \
    "Instance '${INSTANCE_NAME}' is RUNNING.\nPublic IP: ${PUBLIC_IP}" 2>/dev/null || true
