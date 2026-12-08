#!/usr/bin/env bash
# Tenta criar uma VM Always Free (Ampere A1) na Oracle Cloud até conseguir capacidade.
# Variáveis necessárias: OCI_TENANCY, OCI_SUBNET, SSH_PUBLIC_KEY (e ~/.oci/config configurado).
# Opcionais: INSTANCE_NAME, OCPUS, MEMORY_GB, BOOT_GB, MAX_SECONDS, SLEEP_SECONDS.
set -uo pipefail

export SUPPRESS_LABEL_WARNING=True
NAME="${INSTANCE_NAME:-vps-free}"
OCPUS="${OCPUS:-2}"
MEMORY_GB="${MEMORY_GB:-12}"
BOOT_GB="${BOOT_GB:-100}"
MAX_SECONDS="${MAX_SECONDS:-240}"
SLEEP_SECONDS="${SLEEP_SECONDS:-30}"
C="$OCI_TENANCY"

existing_id() {
  local id
  id=$(oci compute instance list -c "$C" --display-name "$NAME" \
    --query "data[?\"lifecycle-state\"!='TERMINATED' && \"lifecycle-state\"!='TERMINATING'].id | [0]" \
    --raw-output 2>/dev/null || true)
  [[ -n "$id" && "$id" != "null" ]] && echo "$id"
}

# Já existe? Então não faz nada.
if existing=$(existing_id); then
  echo "Instância '$NAME' já existe: $existing"
  echo "created=already" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 0
fi

image=$(oci compute image list -c "$C" --operating-system "Canonical Ubuntu" \
  --operating-system-version "24.04" --shape VM.Standard.A1.Flex \
  --sort-by TIMECREATED --sort-order DESC --query 'data[0].id' --raw-output)
ads=()
while IFS= read -r line; do
  [[ -n "$line" ]] && ads+=("$line")
done < <(oci iam availability-domain list -c "$C" --query 'data[].name' --raw-output | tr -d '[]", ')
echo "Imagem: $image"
echo "ADs: ${ads[*]}"

keyfile=$(mktemp)
printf '%s\n' "$SSH_PUBLIC_KEY" > "$keyfile"

start=$(date +%s)
attempt=0
while (( $(date +%s) - start < MAX_SECONDS )); do
  for ad in "${ads[@]}"; do
    attempt=$((attempt + 1))
    echo "[$(date -u +%H:%M:%S)] Tentativa $attempt em $ad"
    out=$(oci --no-retry compute instance launch -c "$C" \
      --availability-domain "$ad" \
      --display-name "$NAME" \
      --shape VM.Standard.A1.Flex \
      --shape-config "{\"ocpus\": $OCPUS, \"memoryInGBs\": $MEMORY_GB}" \
      --image-id "$image" \
      --boot-volume-size-in-gbs "$BOOT_GB" \
      --subnet-id "$OCI_SUBNET" \
      --assign-public-ip true \
      --ssh-authorized-keys-file "$keyfile" \
      --query 'data.id' --raw-output 2>&1)
    rc=$?
    if (( rc == 0 )); then
      echo "Criada! $out"
      echo "created=yes" >> "${GITHUB_OUTPUT:-/dev/null}"
      exit 0
    fi
    if grep -qiE 'out of (host )?capacity|TooManyRequests|InternalError|ServiceUnavailable|"status": (429|5[0-9][0-9])' <<<"$out"; then
      echo "  $(grep -oiE '"message": "[^"]{0,120}' <<<"$out" | head -1)"
      sleep 20
      continue
    fi
    # Timeout de rede: o pedido pode ter chegado à Oracle. Confere antes de seguir.
    if grep -qiE 'ConnectTimeout|ReadTimeout|timed out|ConnectionError|RequestException' <<<"$out"; then
      echo "  Timeout de rede; conferindo se a VM foi criada mesmo assim"
      sleep 30
      if existing=$(existing_id); then
        echo "Criada! $existing"
        echo "created=yes" >> "${GITHUB_OUTPUT:-/dev/null}"
        exit 0
      fi
      continue
    fi
    echo "Erro inesperado:"
    echo "$out"
    exit 1
  done
  sleep "$SLEEP_SECONDS"
done

echo "Sem capacidade nesta rodada ($attempt tentativas). A próxima execução agendada tenta de novo."
echo "created=no" >> "${GITHUB_OUTPUT:-/dev/null}"
exit 0
