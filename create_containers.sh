#!/usr/bin/env bash
# =====================================================================
# SAE5.02 - Création (ou relance) des réseaux et des 6 conteneurs.
# A lancer sur la VM, depuis la racine du dépôt : ./create_containers.sh
# Le script est rejouable : ce qui existe déjà n'est pas recréé.
# Après un redémarrage de la VM, le relancer suffit à remettre SSH en route.
# =====================================================================
set -euo pipefail

IMAGE="ubuntu:26.04"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

INFRA_NET="infra_sae502"; INFRA_SUBNET="192.168.120.0/24"; INFRA_GW="192.168.120.254"
LAN_NET="lan_sites";      LAN_SUBNET="10.10.10.0/29";     LAN_GW="10.10.10.6"
PROXY_HTTP_PORT=80
PROXY_HTTPS_PORT=443

ORDER=(CT-manager CT-db CT-zabbix CT-proxy CT-r1 CT-r2)
NODES=(CT-db CT-zabbix CT-proxy CT-r1 CT-r2)
declare -A IPS=(
  [CT-manager]=192.168.120.10 [CT-db]=192.168.120.20 [CT-zabbix]=192.168.120.21
  [CT-proxy]=192.168.120.50 [CT-r1]=192.168.120.101 [CT-r2]=192.168.120.102
)
declare -A LAN_IPS=([CT-r1]=10.10.10.1 [CT-r2]=10.10.10.2)

echo "==> Réseaux Docker"
create_network() {
  docker network inspect "$1" >/dev/null 2>&1 \
    || docker network create --driver bridge --subnet "$2" --gateway "$3" "$1"
}
create_network "$INFRA_NET" "$INFRA_SUBNET" "$INFRA_GW"
create_network "$LAN_NET" "$LAN_SUBNET" "$LAN_GW"

echo "==> Conteneurs"
for ct in "${ORDER[@]}"; do
  if docker container inspect "$ct" >/dev/null 2>&1; then
    docker start "$ct" >/dev/null
    echo "    $ct existe déjà (démarré)"
    continue
  fi
  extra=()
  case "$ct" in
    CT-manager) extra=(-v "$REPO_DIR:/sae502") ;;                                  # le dépôt est monté dans le manager
    CT-proxy)   extra=(-p "$PROXY_HTTP_PORT:80" -p "$PROXY_HTTPS_PORT:443") ;;     # seul conteneur publié sur la VM
    CT-r1|CT-r2) extra=(--cap-add NET_ADMIN --cap-add NET_RAW --cap-add SYS_ADMIN) ;; # FRR doit modifier les routes
  esac
  docker run -d --name "$ct" --hostname "$ct" \
    --network "$INFRA_NET" --ip "${IPS[$ct]}" \
    --restart unless-stopped "${extra[@]}" "$IMAGE" sleep infinity >/dev/null
  if [[ -n "${LAN_IPS[$ct]:-}" ]]; then
    docker network connect --ip "${LAN_IPS[$ct]}" "$LAN_NET" "$ct"
  fi
  echo "    $ct créé (${IPS[$ct]})"
done

echo "==> SSH et Python dans chaque conteneur (pré-requis d'Ansible)"
for ct in "${ORDER[@]}"; do
  if ! docker exec "$ct" test -x /usr/sbin/sshd; then
    docker exec -e DEBIAN_FRONTEND=noninteractive "$ct" bash -c \
      "apt-get update -q && apt-get install -y -q openssh-server python3 python3-apt sudo" >/dev/null
  fi
  # Pas de systemd dans les conteneurs : sshd est lancé à la main s'il ne tourne pas
  docker exec "$ct" bash -c \
    'mkdir -p /run/sshd; [ -s /run/sshd.pid ] && kill -0 "$(cat /run/sshd.pid)" 2>/dev/null || /usr/sbin/sshd'
done

echo "==> Ansible dans CT-manager (venv Python) + clé SSH"
docker exec -e DEBIAN_FRONTEND=noninteractive CT-manager bash -c '
  set -e
  if [ ! -x /opt/ansible-venv/bin/ansible-playbook ]; then
    apt-get install -y -q python3-venv python3-pip git >/dev/null
    python3 -m venv /opt/ansible-venv
    /opt/ansible-venv/bin/pip install -q ansible
  fi
  mkdir -p /root/.ssh && chmod 700 /root/.ssh
  [ -f /root/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519
  grep -q ansible-venv /root/.bashrc || echo "source /opt/ansible-venv/bin/activate && cd /sae502" >> /root/.bashrc
'

echo "==> Clé publique du manager déposée sur les noeuds (root, uniquement pour le bootstrap)"
PUBKEY="$(docker exec CT-manager cat /root/.ssh/id_ed25519.pub)"
for ct in "${NODES[@]}"; do
  docker exec "$ct" bash -c "mkdir -p /root/.ssh && chmod 700 /root/.ssh \
    && touch /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys \
    && (grep -qxF '$PUBKEY' /root/.ssh/authorized_keys || echo '$PUBKEY' >> /root/.ssh/authorized_keys)"
done

echo "==> Empreintes SSH enregistrées par IP (Ansible se connecte via ansible_host)"
NODE_IPS=""
for ct in "${NODES[@]}"; do NODE_IPS+="${IPS[$ct]} "; done
docker exec CT-manager bash -c "ssh-keyscan -T 5 -t ed25519 $NODE_IPS 2>/dev/null > /root/.ssh/known_hosts"

cat <<EOF

Infrastructure prête. Lancer le déploiement :
  docker exec -it CT-manager bash
  ansible-playbook site.yml --ask-vault-pass
EOF
