# SAÉ5.02 – Supervision automatisée d'un réseau multi-sites avec Ansible

**Auteur :** Lucas Del Cerro – BUT R&T 3e année, IUT de Roanne

## 1. Besoin

Dans un réseau à plusieurs sites, une panne de lien ou de routeur est souvent découverte quand un utilisateur appelle. Le projet déploie, **uniquement avec Ansible**, une maquette avec :

- deux routeurs simulés (FRRouting, OSPF) qui représentent deux sites ;
- une plateforme **Zabbix** qui les surveille en **SNMPv3** et en ping ;
- un accès web à Zabbix en **HTTPS**, par un reverse proxy.

Si un routeur tombe, une alerte apparaît dans Zabbix en moins d'une minute.

## 2. Architecture

Une VM Ubuntu 26.04 avec Docker. Six conteneurs `ubuntu:26.04`, deux réseaux bridge.

| Conteneur  | IP infra_sae502 | IP lan_sites | Rôle |
|------------|-----------------|--------------|------|
| CT-manager | 192.168.120.10  |              | Ansible (venv), dépôt monté en volume sur `/sae502` |
| CT-db      | 192.168.120.20  |              | PostgreSQL (base `zabbix`) |
| CT-zabbix  | 192.168.120.21  |              | Zabbix server + interface web (Apache/PHP) |
| CT-proxy   | 192.168.120.50  |              | nginx reverse proxy HTTPS, **seul conteneur publié** (80/443 de la VM) |
| CT-r1      | 192.168.120.101 | 10.10.10.1   | Routeur FRR (OSPF) + snmpd v3 |
| CT-r2      | 192.168.120.102 | 10.10.10.2   | Routeur FRR (OSPF) + snmpd v3 |

- `infra_sae502` : 192.168.120.0/24 (administration et services)
- `lan_sites` : 10.10.10.0/29 (lien OSPF entre les deux routeurs)

```
 Navigateur ──HTTPS 443──▶ VM ──▶ CT-proxy ──HTTP 80──▶ CT-zabbix ──5432──▶ CT-db
                                                            │
                                               SNMPv3 161 + ping
                                                            ▼
                                     CT-r1 ◀──── OSPF (lan_sites) ────▶ CT-r2

 CT-manager ──SSH 22 (clé ed25519, user-ansible)──▶ tous les conteneurs
 CT-manager ──HTTP──▶ API Zabbix (04_config_zabbix)
```

### Flux

| Source | Destination | Port | Usage |
|--------|-------------|------|-------|
| CT-manager | tous | TCP 22 | Ansible (SSH par clé) |
| CT-manager | CT-zabbix | TCP 80 | API JSON-RPC Zabbix |
| CT-zabbix | CT-db | TCP 5432 | Base Zabbix (seule IP autorisée dans pg_hba) |
| CT-zabbix | CT-r1 / CT-r2 | UDP 161 + ICMP | Collecte SNMPv3 authPriv + ping |
| CT-r1 | CT-r2 | OSPF (IP 89) | Échange des routes (loopbacks) |
| Client | VM:443 → CT-proxy | TCP 443 | Interface web Zabbix |

### Dépendances

- **CT-db avant Zabbix** : sans base, le serveur Zabbix ne démarre pas et l'import du schéma échoue.
- **Zabbix avant 04_config_zabbix** : la configuration passe par l'API web (le rôle attend jusqu'à 60 s qu'elle réponde).
- **Routeurs avant la supervision** : sinon les hôtes sont créés mais restent en alerte.
- **Proxy en dernier** : il ne fait que publier Zabbix ; s'il tombe, la supervision continue de tourner, seul l'accès web est perdu.

## 3. Arborescence du dépôt

```
.
├── create_containers.sh      # réseaux + conteneurs + SSH + Ansible dans CT-manager
├── ansible.cfg
├── site.yml                  # importe 01 à 06 dans l'ordre
├── 01_bootstrap.yml          # rôle common (en root, une seule fois)
├── 02_routeurs.yml           # rôles frr, snmpd
├── 03_supervision.yml        # rôles postgresql, zabbix_server, zabbix_web
├── 04_config_zabbix.yml      # rôle zabbix_config (API)
├── 05_proxy.yml              # rôle nginx_proxy
├── 06_tests.yml              # tests de bout en bout
├── inventory/hosts.ini       # un groupe par fonction
├── group_vars/
│   ├── all/main.yml          # variables du projet
│   ├── all/vault.yml         # secrets chiffrés (ansible-vault)
│   └── routeurs.yml          # zone et réseaux OSPF
├── host_vars/CT-r1.yml, CT-r2.yml   # router-id et loopback
├── requirements.yml          # collections utilisées
└── roles/
    ├── common/         # paquets de base, user-ansible, sudo, clé SSH
    ├── frr/            # FRR + OSPF (template Jinja2 + handler)
    ├── snmpd/          # SNMPv3 authPriv, lecture seule
    ├── postgresql/     # écoute réseau, pg_hba, utilisateur et base
    ├── zabbix_server/  # paquet, import du schéma (une fois), configuration
    ├── zabbix_web/     # Apache + PHP + connexion à la base
    ├── zabbix_config/  # API : groupe, hôtes SNMPv3, éléments, déclencheurs
    └── nginx_proxy/    # certificat auto-signé + reverse proxy HTTPS
```

## 4. Lancement

Pré-requis sur la VM : Docker, accès Internet (paquets Ubuntu et PyPI).

```bash
git clone https://github.com/LB69200/sae502-supervision.git
cd sae502-supervision
./create_containers.sh
docker exec -it CT-manager bash
ansible-playbook site.yml --ask-vault-pass
```

Le mot de passe du Vault est communiqué à part (il n'est jamais versionné).

Lancer un seul composant : `ansible-playbook 02_routeurs.yml --ask-vault-pass`

Accès web : `https://192.168.119.17/zabbix` (compte `Admin`, mot de passe stocké dans le Vault).

**Après un redémarrage de la VM** (pas de systemd dans les conteneurs) :
`./create_containers.sh` relance les conteneurs et SSH, puis `site.yml` relance les services.

## 5. Variables principales

Toutes modifiables sans toucher aux tâches :

| Variable | Fichier | Effet |
|----------|---------|-------|
| `zabbix_ping_interval` | group_vars/all/main.yml | Fréquence du ping (10s) |
| `zabbix_snmp_interval` | group_vars/all/main.yml | Fréquence de collecte SNMP (30s) |
| `zabbix_hostgroup` | group_vars/all/main.yml | Groupe des routeurs dans Zabbix |
| `snmp_user` | group_vars/all/main.yml | Utilisateur SNMPv3 |
| `proxy_cert_days` | group_vars/all/main.yml | Durée de validité du certificat |
| `ospf_area`, `ospf_networks` | group_vars/routeurs.yml | Zone et réseaux OSPF |
| `router_id`, `loopback_ip` | host_vars/CT-rX.yml | Identité de chaque routeur |
| `zabbix_router_items` / `_triggers` | roles/zabbix_config/defaults | Ce qui est surveillé et les alertes |

## 6. Ansible Vault

`group_vars/all/vault.yml` est chiffré (AES256). Il contient :

- le mot de passe de la base Zabbix ;
- le mot de passe du compte `Admin` de Zabbix (le mot de passe d'usine `zabbix` est remplacé automatiquement) ;
- les deux mots de passe SNMPv3 (authentification et chiffrement).

Les variables en clair (`zabbix_db_password`, etc.) pointent vers les `vault_*`. On sait ainsi quelles variables existent sans voir leur valeur.

```bash
ansible-vault view group_vars/all/vault.yml
ansible-vault edit group_vars/all/vault.yml
```

Les tâches qui manipulent ces secrets ont `no_log: true`.

## 7. Idempotence

Relancer `site.yml` une deuxième fois doit donner `changed=0` :

- l'import du schéma Zabbix ne se fait que si la table `users` n'existe pas ;
- l'API Zabbix est toujours interrogée (`*.get`) avant de créer quoi que ce soit (`*.create`) ;
- les services sont démarrés seulement s'ils ne tournent pas ; les redémarrages passent par des handlers ;
- le certificat n'est généré qu'une fois.

## 8. Tests et démonstration

`06_tests.yml` vérifie :

1. OSPF en état `Full` sur les deux routeurs et ping de la loopback voisine ;
2. le processus `zabbix_server` et une requête `snmpget` SNMPv3 vers chaque routeur ;
3. la redirection HTTP → HTTPS et la page de connexion Zabbix via le proxy.

Scénario de panne (sur la VM) :

```bash
docker exec CT-r1 ip link set eth0 down   # coupure de l'interface d'administration de r1
# Zabbix > Monitoring > Problems : "CT-r1 injoignable (ping)" en ~30 s
docker exec CT-r1 ip link set eth0 up     # retour à la normale, l'alerte se résout
docker exec CT-r1 ip route replace default via 192.168.120.254   # la route par défaut saute avec l'interface
```

## 9. Choix techniques

- **Zabbix** plutôt que Prometheus/Grafana : supervision réseau native (SNMP, alertes) dans un seul outil.
- **FRRouting** : vrai démon de routage Linux, mêmes commandes que Cisco (vtysh), OSPF réel entre deux sites.
- **SNMPv3 authPriv** : SNMP v1/v2c envoie la communauté en clair ; v3 authentifie et chiffre.
- **Paquets des dépôts Ubuntu** (Zabbix 7.0 LTS) : pas de dépôt externe à gérer.
- **Apache** pour le frontend : configuration fournie par le paquet, nginx reste seul devant (proxy).
- **API Zabbix via `uri`** : pas de collection supplémentaire, chaque appel est lisible.
- **Un rôle par service** : chaque rôle est réutilisable et testable seul.
- **root uniquement au bootstrap** : ensuite tout passe par `user-ansible` + sudo.

## 10. Limites connues

- Pas de systemd dans les conteneurs : les services doivent être relancés après un reboot (voir §4).
- Certificat auto-signé : avertissement du navigateur.
- Routeurs avec capacités `NET_ADMIN`/`SYS_ADMIN` (nécessaires à FRR).
- Une seule instance de chaque service : pas de haute disponibilité.
- Mots de passe SNMP présents dans `snmpd.conf` sur les routeurs (fichier protégé en 0640).

## 11. Évolutions abandonnées

Prévues dans la première version du cahier des charges, retirées pour tenir le temps imparti :
sauvegarde des configurations (Oxidized), centralisation des logs (rsyslog), CA interne.
