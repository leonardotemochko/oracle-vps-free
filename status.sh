#!/usr/bin/env bash
# Mostra se a VPS existe, em que estado está e se o SSH responde.
# O repositório é público: no log sai só o resumo. IP, chaves do host e regras de rede vão
# num relatório cifrado com a chave pública em STATUS_PUBKEY_FILE (quem tem a privada decifra).
# Variáveis necessárias: OCI_TENANCY, OCI_SUBNET (e ~/.oci/config configurado).
set -uo pipefail

export SUPPRESS_LABEL_WARNING=True
C="$OCI_TENANCY"
report=$(mktemp)

echo "== Instâncias no compartimento"
oci compute instance list -c "$C" --all \
  --query 'data[].{nome:"display-name",estado:"lifecycle-state",shape:shape,ocpus:"shape-config".ocpus,ram_gb:"shape-config"."memory-in-gbs",ad:"availability-domain",criada:"time-created"}' \
  --output table

ids=$(oci compute instance list -c "$C" --all \
  --query "data[?\"lifecycle-state\"!='TERMINATED'].id" --raw-output | tr -d '[]", ' | grep -v '^$')

echo "== Busca em todos os compartimentos e regiões assinadas (instâncias e discos de boot)"
for r in $(oci iam region-subscription list --tenancy-id "$C" --query 'data[]."region-name"' --raw-output | tr -d '[]", '); do
  echo "-- $r"
  oci search resource structured-search --region "$r" \
    --query-text "query instance, bootvolume resources" \
    --query 'data.items[].{tipo:"resource-type",nome:"display-name",estado:"lifecycle-state",criado:"time-created"}' \
    --output table 2>&1 | grep -v '^$' || true
done

echo "== Uso de núcleos Ampere A1 (limite Always Free: 4)"
for ad in $(oci iam availability-domain list -c "$C" --query 'data[].name' --raw-output | tr -d '[]", '); do
  oci limits resource-availability get -c "$C" --service-name compute \
    --limit-name standard-a1-core-count --availability-domain "$ad" \
    --query "data.{ad:'$ad',usado:used,disponivel:available}" --output table 2>&1 | grep -v '^$' || true
done

if [[ -z "$ids" ]]; then
  echo "Nenhuma instância ativa no compartimento raiz: a VPS do workflow NÃO foi criada."
  exit 0
fi

for id in $ids; do
  name=$(oci compute instance get --instance-id "$id" --query 'data."display-name"' --raw-output)
  {
    echo "### $name"
    echo "id: $id"
    oci compute instance list-vnics --instance-id "$id" \
      --query 'data[].{ip_publico:"public-ip",ip_privado:"private-ip"}' --output table
  } >> "$report"
  ip=$(oci compute instance list-vnics --instance-id "$id" --query 'data[0]."public-ip"' --raw-output)

  echo "== $name"
  if [[ -z "$ip" || "$ip" == "null" ]]; then
    echo "Sem IP público."
    continue
  fi
  if timeout 8 bash -c "echo > /dev/tcp/$ip/22" 2>/dev/null; then
    echo "SSH (porta 22): responde"
    {
      echo "Chaves do host SSH (confira na primeira conexão):"
      ssh-keyscan -T 8 "$ip" 2>/dev/null | ssh-keygen -lf - 2>/dev/null
    } >> "$report"
  else
    echo "SSH (porta 22): não responde (VM ainda subindo, ou porta fechada na rede)"
  fi
  for p in 80 443; do
    if timeout 5 bash -c "echo > /dev/tcp/$ip/$p" 2>/dev/null; then
      echo "Porta $p: responde"
    else
      echo "Porta $p: fechada"
    fi
  done
done

{
  echo "### Regras de entrada da sub-rede"
  for sl in $(oci network subnet get --subnet-id "$OCI_SUBNET" --query 'data."security-list-ids"' --raw-output | tr -d '[]", '); do
    oci network security-list get --security-list-id "$sl" \
      --query 'data."ingress-security-rules"[].{protocolo:protocol,origem:source,porta_min:"tcp-options"."destination-port-range".min,porta_max:"tcp-options"."destination-port-range".max}' \
      --output table
  done
} >> "$report" 2>&1

# Relatório cifrado: chave AES aleatória, cifrada com RSA-OAEP.
if [[ -n "${STATUS_PUBKEY_FILE:-}" && -f "$STATUS_PUBKEY_FILE" ]]; then
  K=$(openssl rand -hex 32)
  export K
  echo "RELATORIO_CHAVE=$(printf '%s' "$K" | openssl pkeyutl -encrypt -pubin -inkey "$STATUS_PUBKEY_FILE" \
    -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 | base64 -w0)"
  echo "RELATORIO=$(openssl enc -aes-256-cbc -pbkdf2 -salt -pass env:K -in "$report" | base64 -w0)"
fi
