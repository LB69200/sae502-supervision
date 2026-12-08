# SAÉ5.02 – Supervision automatisée d'un réseau multi-sites avec Ansible

**Auteur :** Lucas Del Cerro – BUT R&T 3e année, IUT de Roanne

> **État au 8 décembre (présentation intermédiaire)** : l'infrastructure, le bootstrap et les routeurs sont déployés par Ansible. La partie supervision (PostgreSQL, Zabbix, proxy HTTPS) est en cours sur la branche `dev`, pour la démonstration du 14 décembre.

## 1. Besoin

Dans un réseau à plusieurs sites, une panne de lien ou de routeur est souvent découverte quand un utilisateur appelle. Le projet déploie, **uniquement avec Ansible**, une maquette avec :

- deux routeurs simulés (FRRouting, OSPF) qui représentent deux sites ;
- une plateforme **Zabbix** qui les surveille en **SNMPv3** et en ping ;
- un accès web à Zabbix en **HTTPS**, par un reverse proxy.

Objectif : si un routeur tombe, une alerte apparaît dans Zabbix en moins d'une minute.

## 2. Avancement

| | Élément | État |
|---|---------|------|
| ✅ | Script de création des 2 réseaux et des 6 conteneurs (`create_containers.sh`) | Fait |
| ✅ | Inventaire, `ansible.cfg`, variables (`group_vars`, `host_vars`) | Fait |
| ✅ | Ansible Vault (mots de passe SNMPv3) | Fait |
| ✅ | Rôle `common` : compte `user-ansible`, sudo, clé SSH | Fait |
| ✅ | Rôle `frr` : OSPF entre les deux routeurs (template Jinja2 + handler) | Fait |
| ✅ | Rôle `snmpd` : SNMPv3 authPriv sur les routeurs | Fait |
| ✅ | Playbook de tests (OSPF Full, ping des loopbacks, snmpd) | Fait |
| 🔜 | Rôle `postgresql` : base de données Zabbix | D'ici le 14/12 (branche `dev`) |
| 🔜 | Rôles `zabbix_server` et `zabbix_web` | D'ici le 14/12 (branche `dev`) |
| 🔜 | Rôle `zabbix_config` : hôtes, éléments et alertes via l'API | D'ici le 14/12 (branche `dev`) |
| 🔜 | Rôle `nginx_proxy` : accès HTTPS avec certificat auto-signé | D'ici le 14/12 (branche `dev`) |
| ❌ | Alertes envoyées par mail | Voulu, non réalisé |
| ❌ | Désactiver le compte root en SSH après le bootstrap | Voulu, non réalisé |
| ❌ | Sauvegarde des configurations des routeurs (Oxidized) | Abandonné (temps) |
| ❌ | Centralisation des logs (rsyslog) | Abandonné (temps) |

## 3. Architecture

Une VM Ubuntu 26.04 avec Docker. Six conteneurs `ubuntu:26.04`, deux réseaux bridge.

| Conteneur  | IP infra_sae502 | IP lan_sites | Rôle |
|------------|-----------------|--------------|------|
| CT-manager | 192.168.120.10  |              | Ansible (venv), dépôt monté en volume sur `/sae502` |
| CT-r1      | 192.168.120.101 | 10.10.10.1   | Routeur FRR (OSPF) + snmpd v3 |
| CT-r2      | 192.168.120.102 | 10.10.10.2   | Routeur FRR (OSPF) + snmpd v3 |
| CT-db      | 192.168.120.20  |              | PostgreSQL *(à venir)* |
| CT-zabbix  | 192.168.120.21  |              | Zabbix server + web *(à venir)* |
| CT-proxy   | 192.168.120.50  |              | nginx HTTPS, seul conteneur publié *(à venir)* |

- `infra_sae502` : 192.168.120.0/24 (administration et services)
- `lan_sites` : 10.10.10.0/29 (lien OSPF entre les deux routeurs)

```
 Navigateur ──HTTPS──▶ CT-proxy ──▶ CT-zabbix ──▶ CT-db          (à venir)
                                        │
                                  SNMPv3 + ping
                                        ▼
                     CT-r1 ◀──── OSPF (lan_sites) ────▶ CT-r2     (fait)

 CT-manager ──SSH 22 (clé ed25519, user-ansible)──▶ tous les conteneurs
```

### Volumes

- Le dépôt (sur la VM) est monté en volume dans CT-manager sur `/sae502` : une modification sur la VM est vue tout de suite par Ansible.
- Pas de volume pour les autres conteneurs (limite : les données de la base seront perdues si le conteneur est supprimé).

### Flux et ports

| Source | Destination | Port | Usage | État |
|--------|-------------|------|-------|------|
| CT-manager | tous les conteneurs | TCP 22 (SSH) | Ansible, clé ed25519, compte user-ansible | Fait |
| CT-r1 | CT-r2 | OSPF (protocole IP 89) | Échange des routes (loopbacks) | Fait |
| CT-zabbix | CT-r1 / CT-r2 | UDP 161 (SNMPv3) + ICMP | Collecte chiffrée + ping | À venir |
| CT-zabbix | CT-db | TCP 5432 | Base Zabbix (seule l'IP de Zabbix autorisée) | À venir |
| CT-manager | CT-zabbix | TCP 80 | API Zabbix (configuration automatique) | À venir |
| Navigateur | VM → CT-proxy | TCP 443 (80 redirigé) | Interface web Zabbix en HTTPS, seuls ports publiés | À venir |

### Dépendances

- Routeurs avant la supervision : il faut quelque chose à surveiller.
- CT-db avant Zabbix : sans base, Zabbix ne démarre pas.
- Proxy en dernier : s'il tombe, la supervision continue, seul l'accès web est perdu.

## 4. Arborescence

```
.
├── create_containers.sh      # réseaux + conteneurs + SSH + Ansible dans CT-manager
├── ansible.cfg
├── site.yml                  # importe les playbooks dans l'ordre
├── 01_bootstrap.yml          # rôle common (en root, une seule fois)
├── 02_routeurs.yml           # rôles frr, snmpd
├── 03_tests.yml              # tests
├── inventory/hosts.ini       # un groupe par fonction
├── group_vars/
│   ├── all/main.yml          # variables du projet
│   ├── all/vault.yml         # secrets chiffrés (ansible-vault)
│   └── routeurs.yml          # zone et réseaux OSPF
├── host_vars/CT-r1.yml, CT-r2.yml   # router-id et loopback
└── roles/
    ├── common/   # paquets de base, user-ansible, sudo, clé SSH
    ├── frr/      # FRR + OSPF (template Jinja2 + handler)
    └── snmpd/    # SNMPv3 authPriv, lecture seule
```

## 5. Lancement

Pré-requis sur la VM : Docker et un accès Internet.

```bash
git clone https://github.com/LB69200/sae502-supervision.git
cd sae502-supervision
./create_containers.sh
docker exec -it CT-manager bash
ansible-playbook site.yml --ask-vault-pass
```

Le mot de passe du Vault est communiqué à part (il n'est jamais versionné).

## 6. Fonctionnement Ansible

- **Ordre** : `01_bootstrap.yml` est le seul lancé en root ; il crée le compte `user-ansible` utilisé ensuite avec sudo. Puis `02_routeurs.yml`, puis `03_tests.yml`.
- **Un rôle par service** : chaque rôle peut être relancé ou réutilisé seul (`snmpd` servira aussi pour un serveur qui n'est pas un routeur).
- **Variables** : on change le comportement sans toucher aux tâches.

| Variable | Fichier | Effet |
|----------|---------|-------|
| `ospf_area`, `ospf_networks` | group_vars/routeurs.yml | Zone et réseaux OSPF |
| `router_id`, `loopback_ip` | host_vars/CT-rX.yml | Identité de chaque routeur |
| `snmp_user` | group_vars/all/main.yml | Utilisateur SNMPv3 |

- **Vault** : `group_vars/all/vault.yml` (AES256) contient les deux mots de passe SNMPv3. Le dépôt est partagé, donc aucun secret n'est en clair. `ansible-vault view group_vars/all/vault.yml` pour le lire.
- **Idempotence** : FRR et snmpd ne redémarrent que si leur configuration change (handlers). Un 2e lancement donne `changed=0`.

## 7. Choix techniques

- **FRRouting** : un vrai routeur OSPF sous Linux, commandes proches de Cisco (vtysh), sans GNS3 ni matériel.
- **SNMPv3 authPriv** : la v2c envoie la communauté en clair ; la v3 authentifie et chiffre.
- **Zabbix** (à venir) plutôt que Prometheus : SNMP, ping et alertes dans un seul outil.
- **Docker** : léger, une seule VM, tout se recrée en quelques minutes.

## 8. Difficultés et limites

- **Pas de systemd dans les conteneurs** : les services sont lancés à la main (`frrinit.sh`, module `service` avec `use: service`). Après un redémarrage de la VM, il faut relancer `./create_containers.sh` puis `site.yml`.
- **Empreintes SSH** : Ansible se connecte par IP, donc les empreintes sont enregistrées par IP avec `ssh-keyscan`.
- **Routeurs avec des droits élevés** (`NET_ADMIN`), nécessaires à FRR.
