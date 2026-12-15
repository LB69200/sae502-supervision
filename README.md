# SAÉ5.02 – Supervision automatisée d'un réseau multi-sites avec Ansible

**Auteur :** Lucas Del Cerro – BUT R&T 3e année, IUT de Roanne

> **État au 8 décembre (présentation intermédiaire)** : l'infrastructure, la préparation des machines et les deux routeurs sont déployés par Ansible et testés.
> La partie supervision (base de données, Zabbix, proxy HTTPS) est en cours sur la branche `dev`, pour la démonstration du 14 décembre.

---

## 1. Besoin et problématique

**Le constat :** dans une entreprise à plusieurs sites (par exemple un siège et une agence reliés par des routeurs), une panne de lien ou de routeur est souvent découverte quand un utilisateur appelle. On perd du temps et on cherche la panne à l'aveugle.

**Le besoin :**

1. une **supervision** qui surveille les équipements en permanence et alerte dès qu'il y a un problème ;
2. un **déploiement automatique** : installé à la main, c'est long, source d'erreurs et impossible à refaire à l'identique.

**La problématique :** comment déployer automatiquement un réseau multi-sites et sa supervision, de façon fiable et reproductible ?

**La réponse :** une maquette où deux routeurs simulent deux sites. Zabbix les surveille et lève une alerte en ~30 secondes si l'un tombe. **Tout est installé par Ansible, avec une seule commande.**

| | Aujourd'hui | À terme (démo du 14/12) |
|---|---|---|
| Ce que fait le projet | Crée 2 routeurs qui s'échangent leurs routes (OSPF) et qu'on peut interroger de façon sécurisée (SNMPv3) | En plus : Zabbix surveille les routeurs et affiche une alerte si l'un tombe, consultable en HTTPS dans un navigateur |

---

## 2. Périmètre

| | Élément | État |
|---|---------|------|
| ✅ | Création automatique des 2 réseaux et des 6 conteneurs | Fait |
| ✅ | Inventaire, configuration d'Ansible, variables | Fait |
| ✅ | Mots de passe chiffrés (Ansible Vault) | Fait |
| ✅ | Préparation des machines : compte d'administration dédié, sudo, clé SSH | Fait |
| ✅ | Routage OSPF entre les deux routeurs | Fait |
| ✅ | SNMPv3 sécurisé sur les routeurs | Fait |
| ✅ | Tests automatiques (routeurs voisins, ping entre sites, SNMP actif) | Fait |
| 🔜 | Base de données PostgreSQL | D'ici le 14/12 (branche `dev`) |
| 🔜 | Serveur et interface web Zabbix | D'ici le 14/12 (branche `dev`) |
| 🔜 | Configuration automatique de Zabbix : routeurs, mesures, alertes | D'ici le 14/12 (branche `dev`) |
| 🔜 | Proxy HTTPS (porte d'entrée sécurisée) | D'ici le 14/12 (branche `dev`) |
| ❌ | Alertes envoyées par mail | Voulu, non réalisé |
| ❌ | Bloquer le compte root en SSH après l'installation | Voulu, non réalisé |
| ❌ | Sauvegarde automatique des configurations des routeurs (Oxidized) | Abandonné (temps) |
| ❌ | Centralisation des journaux (rsyslog) | Abandonné (temps) |

---

## 3. Architecture

**Une seule VM Ubuntu 26.04 avec Docker.** Docker crée des conteneurs : des mini-machines légères qui démarrent en quelques secondes et se recréent facilement. Les 6 conteneurs partent de la même image `ubuntu:26.04` et ont chacun **un seul rôle** et **une IP fixe**, pour qu'Ansible les retrouve toujours.

| Conteneur  | IP infra_sae502 | IP lan_sites | Rôle | État |
|------------|-----------------|--------------|------|------|
| CT-manager | 172.20.0.10  |              | Le chef : contient Ansible et pilote tous les autres | Fait |
| CT-r1      | 172.20.0.101 | 10.10.10.1   | Routeur du site 1 : FRR (OSPF) + SNMPv3 | Fait |
| CT-r2      | 172.20.0.102 | 10.10.10.2   | Routeur du site 2 : FRR (OSPF) + SNMPv3 | Fait |
| CT-db      | 172.20.0.20  |              | Base de données de Zabbix (PostgreSQL) | À venir |
| CT-zabbix  | 172.20.0.21  |              | Outil de supervision + son interface web | À venir |
| CT-proxy   | 172.20.0.50  |              | Porte d'entrée HTTPS, **seul conteneur accessible de l'extérieur** | À venir |

### Réseaux

Deux réseaux séparés, comme en entreprise (on sépare la gestion du trafic entre sites) :

| Réseau | Adresse | Qui est dessus | Rôle |
|--------|---------|----------------|------|
| `infra_sae502` | 172.20.0.0/24 (passerelle .254) | Tous les conteneurs | Administration (Ansible) et services (supervision) |
| `lan_sites` | 10.10.10.0/29 | Les 2 routeurs | Lien entre les deux sites, échange des routes OSPF |

- Les routeurs ont **deux adresses** parce qu'ils sont branchés sur les deux réseaux.
- **/29** = 8 adresses dont 6 utilisables : les 2 routeurs, la passerelle et un peu de marge. Pas de gaspillage pour un simple lien.
- **/24** pour l'administration : de la place pour ajouter des machines.
- **172.20.0.0/24** : plage privée choisie pour ne **jamais chevaucher** le réseau de l'IUT (192.168.112.0/20) où se trouve la VM.

### Schéma

```
 Admin (navigateur) ──HTTPS 443──▶ CT-proxy ──▶ CT-zabbix ──5432──▶ CT-db     (à venir)
                                                   │
                                         SNMPv3 (UDP 161) + ping
                                                   ▼
                          CT-r1 ◀──── OSPF (lan_sites) ────▶ CT-r2           (fait)

 CT-manager ──SSH 22 (clé, compte user-ansible)──▶ tous les conteneurs       (fait)
```

- **En haut** : l'administrateur ouvre l'interface web de Zabbix dans son navigateur. Il passe par le proxy, qui chiffre la connexion. Zabbix lit ses données dans la base.
- **Au milieu** : Zabbix interroge les routeurs (SNMPv3 + ping) pour savoir s'ils sont vivants.
- **En bas** : les deux routeurs se parlent en OSPF et apprennent à se joindre.
- **Tout en bas** : le chef configure tous les conteneurs en SSH.

### Volumes

- Le dossier du projet (sur la VM) est **monté dans CT-manager** : toute modification sur la VM est vue tout de suite par Ansible, sans recopier.
- Les autres conteneurs n'ont pas de volume. **Limite** : si on supprime le conteneur de la base, ses données sont perdues (amélioration possible : un volume pour la base).

### Flux et ports

| De | Vers | Port | À quoi ça sert | État |
|----|------|------|----------------|------|
| CT-manager | tous les conteneurs | TCP 22 (SSH) | Ansible configure les machines, avec une clé | Fait |
| CT-r1 | CT-r2 | OSPF (protocole IP n°89, pas de port) | Les routeurs s'échangent leurs routes | Fait |
| CT-zabbix | CT-r1 / CT-r2 | UDP 161 (SNMPv3) + ping | Zabbix demande leur état aux routeurs | À venir |
| CT-zabbix | CT-db | TCP 5432 | Zabbix range ses données (seule son IP est autorisée) | À venir |
| CT-manager | CT-zabbix | TCP 80 | Ansible configure Zabbix automatiquement (API) | À venir |
| Navigateur | VM → CT-proxy | TCP 443 (le 80 redirige vers 443) | Interface web de Zabbix, **seuls ports ouverts vers l'extérieur** | À venir |

### Dépendances (ordre obligatoire)

1. **Les routeurs d'abord** : il faut quelque chose à surveiller.
2. **La base avant Zabbix** : sans base, Zabbix ne démarre pas.
3. **Zabbix avant sa configuration** : on ne peut lui dire quoi surveiller que s'il tourne.
4. **Le proxy en dernier** : ce n'est qu'une porte d'entrée.

**Et si un élément tombe ?**

- La base tombe : Zabbix s'arrête.
- Le proxy tombe : la supervision continue, on perd seulement l'accès web.
- Un routeur tombe : l'autre perd son voisin OSPF, et Zabbix lève une alerte.
- Le chef tombe : rien ne s'arrête, il ne sert qu'à installer.

---

## 4. Automatisation avec Ansible

**Ansible** installe et configure tout à notre place. Il se connecte aux machines en SSH, **sans rien installer dessus** (juste Python). On décrit ce qu'on veut dans des fichiers lisibles (YAML).

**La plus-value :**

| Sans Ansible | Avec Ansible |
|--------------|--------------|
| Des dizaines de commandes à la main, sur chaque machine | Une seule commande |
| Oublis, fautes de frappe, ordre pas respecté | Toujours le même résultat, dans le bon ordre |
| Impossible à refaire à l'identique | Reproductible pour un autre site |
| Rien n'est documenté | Les fichiers servent de documentation, versionnée sur Git |

### Hiérarchie

```
site.yml                       → le chef d'orchestre : lance les étapes dans l'ordre
 ├── 01_bootstrap.yml          → étape 1 : préparer les machines
 │     └── rôle common
 ├── 02_routeurs.yml           → étape 2 : configurer les routeurs
 │     ├── rôle frr
 │     └── rôle snmpd
 └── 03_tests.yml              → étape 3 : vérifier que tout marche
```

**Un playbook = une étape. Un rôle = un service.** Si une étape plante, on sait laquelle et on la relance seule.

### Inventaire : la liste des machines

Les machines sont rangées **par groupe selon leur fonction**. Chaque étape vise un groupe (la config OSPF ne s'applique qu'au groupe `routeurs`).

```ini
[manager]
CT-manager ansible_host=172.20.0.10

[routeurs]
CT-r1 ansible_host=172.20.0.101
CT-r2 ansible_host=172.20.0.102

[db]       → CT-db      172.20.0.20
[zabbix]   → CT-zabbix  172.20.0.21
[proxy]    → CT-proxy   172.20.0.50
```

### Les étapes (playbooks)

| Étape | Ce qu'elle fait | Pourquoi à ce moment |
|-------|-----------------|----------------------|
| **01 – Bootstrap** | Crée sur chaque machine un compte d'administration dédié (`user-ansible`), lui donne les droits sudo et dépose la clé SSH du chef | **Seule étape faite en root.** Ensuite tout passe par ce compte (principe du moindre privilège) |
| **02 – Routeurs** | Installe FRR, active OSPF, génère la configuration de chaque routeur, installe SNMPv3 | Il faut le réseau avant de le surveiller |
| **03 – Tests** | Vérifie que les routeurs sont voisins OSPF, qu'ils se joignent entre sites et que SNMP tourne | En dernier, pour prouver que tout fonctionne |
| *À venir* | Base → Zabbix → configuration de Zabbix → proxy | Dans l'ordre des dépendances (§3) |

### Les rôles

| Rôle | Ce qu'il fait |
|------|---------------|
| **common** | La base de chaque machine : paquets essentiels, compte `user-ansible`, sudo, clé SSH |
| **frr** | Installe le routeur, active OSPF, écrit la config à partir d'un **modèle** rempli avec les variables du routeur, redémarre seulement si la config change |
| **snmpd** | Installe SNMP, crée l'utilisateur SNMPv3 chiffré en **lecture seule**, démarre le service |

Un rôle est une **brique réutilisable** : pour ajouter un 3e site, on réutilise les mêmes rôles en changeant seulement les variables.

Chaque rôle contient : des **tâches** (ce qu'on fait), des **modèles** (fichiers de config à remplir), des **handlers** (redémarrages faits seulement si quelque chose a changé).

### Variables : changer le comportement sans toucher aux tâches

Ce qui change d'une machine à l'autre est en variable, **de la plus générale à la plus précise** (la plus précise est prioritaire) :

| Niveau | Fichier | Exemple |
|--------|---------|---------|
| Toutes les machines | `group_vars/all/main.yml` | nom du compte admin, utilisateur SNMP `supervision` |
| Groupe routeurs | `group_vars/routeurs.yml` | zone OSPF `0`, réseau OSPF `10.10.10.0/29` |
| Un seul routeur | `host_vars/CT-r1.yml` | identifiant `1.1.1.1`, loopback `1.1.1.1/32` |

```yaml
# host_vars/CT-r1.yml
router_id: 1.1.1.1
loopback_ip: 1.1.1.1/32
```

La configuration OSPF de chaque routeur est générée à partir d'**un seul modèle**, rempli avec ces variables :

```
router ospf
 ospf router-id 1.1.1.1
 network 10.10.10.0/29 area 0
 network 1.1.1.1/32 area 0
```

### Ansible Vault : les mots de passe chiffrés

- Le fichier `group_vars/all/vault.yml` est **chiffré en AES256**. Il contient les **2 mots de passe SNMPv3** (authentification et chiffrement).
- **Pourquoi :** le dépôt est partagé sur GitHub ; sans chiffrement, n'importe qui lirait les mots de passe.
- Le mot de passe du Vault n'est **jamais** dans le dépôt : il est demandé au lancement.
- À terme, le Vault contiendra aussi le mot de passe de la base et celui de l'admin Zabbix.

Ce qu'on voit dans le fichier :
```
$ANSIBLE_VAULT;1.1;AES256
62636335626131663566656362613237356636666635616530623865316366313962...
```

### Idempotence : relancer sans risque

Relancer le déploiement **ne refait que ce qui manque** :

- un paquet déjà installé n'est pas réinstallé ;
- un service n'est redémarré **que si sa configuration a changé** (handlers) ;
- un service n'est démarré que s'il ne tourne pas déjà.

Au 2e lancement : **`changed=0`**, rien ne bouge.

---

## 5. Justification des choix

| Choix | Pourquoi |
|-------|----------|
| **Ansible** | Automatiser, éviter les erreurs, tout refaire à l'identique, sans agent sur les machines |
| **Docker** plutôt que des VM | Léger, tout tient sur une VM, se recrée en quelques minutes |
| **FRR** (routeurs virtuels) | Un vrai routeur sous Linux, commandes proches de Cisco. La démo ne dépend pas du matériel de la salle, et tout s'automatise |
| **OSPF** | Le standard en entreprise ; les routes se mettent à jour toutes seules si un lien change |
| **Zone OSPF 0** | La zone principale, obligatoire ; une seule zone suffit pour 2 routeurs |
| **Router-ID 1.1.1.1 / 2.2.2.2** | Uniques et lisibles : on reconnaît le routeur tout de suite |
| **Loopback /32** | Une adresse stable qui ne tombe jamais tant que le routeur est allumé |
| **SNMPv3 authPriv** | Les versions 1 et 2c envoient le mot de passe en clair ; la v3 authentifie (SHA) **et** chiffre (AES) |
| **SNMP en lecture seule** | La supervision ne fait que lire, personne ne peut modifier un routeur par SNMP |
| **Zabbix** plutôt que Prometheus/Grafana | Surveillance réseau (SNMP, ping) et alertes dans un seul outil |
| **Compte `user-ansible`** plutôt que root | Moindre privilège : root ne sert qu'à la 1re étape |
| **Clé SSH ed25519** | Plus récente et plus sûre que RSA ; pas de mot de passe qui circule |
| **Proxy HTTPS** | Une seule porte d'entrée sécurisée ; Zabbix reste caché |
| **Paquets officiels Ubuntu** | Zabbix 7.0 LTS (support long), pas de dépôt externe à maintenir |

### Valeurs de la supervision (à venir)

| Valeur | Pourquoi |
|--------|----------|
| Ping toutes les **10 s** | Détecter vite une panne sans surcharger le réseau |
| Alerte après **3 pings ratés (~30 s)** | Un paquet perdu peut être un hasard ; trois d'affilée, c'est une vraie panne. On évite les fausses alertes |
| SNMP toutes les **30 s** | L'état d'un routeur change moins vite que sa disponibilité |
| Alerte « plus de données SNMP » après **90 s** | 3 collectes ratées (3 × 30 s), même logique que le ping |
| Certificat valable **365 jours** | Durée classique d'un certificat |

---

## 6. Qualité du dépôt et démarche

**Organisation du dépôt :**

```
.
├── README.md                 # ce document
├── create_containers.sh      # crée les réseaux et les conteneurs, prépare SSH
├── ansible.cfg               # réglages d'Ansible (compte, clé, sudo)
├── site.yml                  # lance les étapes dans l'ordre
├── 01_bootstrap.yml          # étape 1 : préparation des machines
├── 02_routeurs.yml           # étape 2 : routeurs
├── 03_tests.yml              # étape 3 : tests
├── inventory/hosts.ini       # liste des machines par groupe
├── group_vars/               # variables par groupe (+ vault.yml chiffré)
├── host_vars/                # variables par routeur
└── roles/                    # un dossier par service : common, frr, snmpd
```

- Les étapes à la racine, un dossier par rôle, **les variables séparées des mots de passe**.
- Le code est **vérifié par ansible-lint** (outil de contrôle qualité) : 0 erreur.
- Les fichiers sensibles (clés, mot de passe du Vault) sont exclus du dépôt (`.gitignore`).
- Deux branches : `main` (version stable présentée) et `dev` (supervision en cours).

**Démarche :**

1. Un premier cahier des charges, trop ambitieux (sauvegardes, logs, 8 conteneurs).
2. Simplifié pour rester réaliste dans le temps imparti.
3. Avancement par étapes : d'abord une base propre et testée (machines + réseau), ensuite la supervision.

---

## 7. Difficultés, solutions et limites

| Difficulté | Solution |
|------------|----------|
| **Pas de gestionnaire de services (systemd) dans les conteneurs** : rien ne démarre tout seul | Les services sont lancés par Ansible lui-même |
| **Ansible a besoin de SSH et de Python** sur les machines pour travailler | Un script de départ crée les conteneurs et installe ces prérequis |
| **Les empreintes SSH** bloquaient la connexion | Elles sont enregistrées automatiquement par adresse IP, comme Ansible se connecte |
| **FRR a besoin de modifier les routes** dans le conteneur | Droits réseau supplémentaires donnés uniquement aux routeurs |
| **Le paquet Ubuntu de Zabbix** ne lit pas sa configuration web au même endroit que le paquet officiel | Chemin trouvé dans le code du paquet (`/etc/zabbix/zabbix.conf.php`) et mis en variable |
| **Mot de passe Admin refusé par Zabbix** : sa politique interdit un mot de passe qui contient le nom d'utilisateur | Nouveau mot de passe conforme, stocké dans le Vault |
| **Coupures SSH de la VM** : le réseau Docker (192.168.120.0/24) était inclus dans le réseau de l'IUT où est la VM (192.168.112.0/20), la VM mélangeait les deux | Réseau Docker déplacé sur **172.20.0.0/24**, une plage privée sans rapport avec celle de l'IUT |

**Limites actuelles :**

- Après un redémarrage de la VM, il faut relancer le script puis le déploiement.
- Un seul exemplaire de chaque service : pas de secours en cas de panne.
- Les routeurs ont des droits élevés.
- La base n'aura pas de volume : ses données seraient perdues si on supprime le conteneur.
- Le certificat HTTPS sera auto-signé : le navigateur affichera un avertissement.

---

## 8. Démonstration prévue (14 décembre)

1. **Déployer** : une seule commande installe tout sur des conteneurs vides, puis les tests confirment.
2. **Casser** : on coupe l'interface d'un routeur. Zabbix ne le joint plus et affiche « routeur injoignable » en ~30 s.
3. **Réparer** : on remet l'interface, l'alerte disparaît.
4. **Idempotence** : on relance le déploiement, rien ne change (`changed=0`).

---

## 9. Lancement

Prérequis sur la VM : Docker et un accès Internet.

```bash
git clone https://github.com/LB69200/sae502-supervision.git
cd sae502-supervision
./create_containers.sh
docker exec -it CT-manager bash
ansible-playbook site.yml --ask-vault-pass
```

---

## 10. Lexique

| Mot | Sens |
|-----|------|
| **Playbook** | Une étape du déploiement (liste ordonnée de choses à faire) |
| **Rôle** | Un paquet de tâches pour un seul service, réutilisable |
| **Inventaire** | La liste des machines et de leurs adresses, par groupe |
| **Variable** | Une valeur qu'on change sans toucher au code |
| **Vault** | Fichier chiffré qui cache les mots de passe |
| **Handler** | Action (redémarrage) faite seulement si quelque chose a changé |
| **Idempotence** | Relancer ne change rien si tout est déjà en place |
| **OSPF** | Protocole qui permet aux routeurs de s'échanger leurs routes automatiquement |
| **SNMP** | Protocole pour demander son état à un équipement réseau |
| **FRR** | Logiciel qui transforme une machine Linux en routeur |
| **Proxy** | Intermédiaire qui sert de porte d'entrée unique et sécurisée |
