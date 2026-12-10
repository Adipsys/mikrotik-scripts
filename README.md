# mikrotik-scripts

Scripts RouterOS pour les routeurs MikroTik dont le HotSpot utilise le portail captif HotspotManager.

| Script | Rôle | RouterOS | Préfixe du journal |
|---|---|---|---|
| `hotspot-acme-letsencrypt.rsc` | HTTPS du HotSpot : nom IP Cloud, certificat Let's Encrypt, API de portail captif | 7.23 et plus | `acme:` |
| `routeros-upgrade.rsc` | Mise à jour vers la dernière RouterOS v7 stable et RouterBOOT, étape par étape | 6.48 et plus, 7.x | `upgrade:` |

Ils se lancent en tâche Cloutik, depuis le terminal ou avec `/import`. Tous les messages vont dans le journal du
routeur.

## hotspot-acme-letsencrypt.rsc

Seuls les **serveurs HotSpot actifs dont le `login.html` appelle HotspotManager** (`hotspot.php?login_url=`) sont
configurés. Les autres serveurs HotSpot (portail local…) et ceux qui sont désactivés ne sont pas touchés.

Ce que fait le script, dans l'ordre :

1. Vérifie que RouterOS est en 7.23 ou plus.
2. Active le DDNS MikroTik IP Cloud et récupère le nom du routeur (`xxxx.sn.mynetname.net`).
3. Obtient un certificat Let's Encrypt pour ce nom avec le client ACME de RouterOS, ou reprend celui qui existe, et
   attend jusqu'à 3 minutes qu'il soit émis. RouterOS le renouvelle ensuite.
4. Pour chaque profil HotSpot concerné : met le nom HTTPS et le certificat, et ajoute les méthodes de connexion
   `http-pap` et `https` si elles manquent (les méthodes existantes sont gardées).
5. Fait pointer l'option DHCP 114 (API de portail captif, RFC 8910) vers le nouveau nom HTTPS : les options de code 114
   existantes sont mises à jour ; sinon une option `iOS-CNA` est créée et ajoutée aux réseaux DHCP qui servent les
   interfaces HotSpot.
6. Vérifie `api.json` dans le dossier du HotSpot (API de portail captif servie sur `/api`) : le crée s'il manque, le
   reconstruit si ce n'est pas un fichier de portail captif (l'ancien est gardé en `api.json.bak`) et corrige les
   guillemets de l'URL du portail.

Ce qu'il ne modifie jamais : pare-feu, RADIUS, DNS, services d'administration, certificats non gérés par ACME, autres
options DHCP.

Prérequis : IP Cloud disponible sur le routeur, et Let's Encrypt capable de valider le nom IP Cloud.

En cas d'échec : le script s'arrête à la première vérification qui échoue (version, IP Cloud, certificat), avant de
modifier un profil HotSpot. Un profil HotSpot qui ne peut pas être configuré est remis dans son état d'origine, puis le
script s'arrête. Le dernier message indique `completed successfully` ou `completed with N error(s)`.

Le script peut être relancé : il reprend le certificat existant et ne change que ce qui manque encore.

## routeros-upgrade.rsc

Met à jour le routeur une étape à la fois : v6 → dernière 6.49 → dernière v7 stable → RouterBOOT. Chaque étape
redémarre le routeur, et l'étape suivante se lance toute seule après le redémarrage.

Le script installe le script `upgrade-routeros` et un scheduler de démarrage `upgrade-auto`, puis lance la première
étape. Le scheduler est supprimé à la fin (`DONE`) ou à n'importe quel `STOP`.

À chaque étape :

- si le routeur vient de démarrer, attente de 60 s pour que le WAN et le DNS soient prêts ;
- contrôle de la mémoire et de l'espace libres, sauvegarde et export (`before-upgrade-<version>`, dans `flash/` si le
  routeur en a un), puis téléchargement de la nouvelle version ;
- redémarrage seulement si le téléchargement est confirmé ;
- sur les routeurs `smips` (hAP lite…), téléchargement en plus du paquet HotSpot séparé à partir de RouterOS 7.20 ; si
  ce téléchargement échoue, arrêt sans redémarrage.

`STOP` : l'étape a été annulée sans redémarrage. Lire le message, corriger la cause, puis relancer le script.
`DONE` : le routeur est à jour (RouterOS et RouterBOOT).

À lancer par vagues et en dehors des heures d'ouverture : chaque étape redémarre le routeur.

`src/routeros-upgrade-step.rsc` est la source d'une étape. `routeros-upgrade.rsc` est généré à partir d'elle et ne doit
pas être modifié à la main :

```sh
python3 build-routeros-upgrade.py
```

## Chargeurs

Au lieu de coller un script, on colle une seule fois son chargeur, dans `loaders/` (même nom de fichier). Le chargeur
télécharge le script depuis la branche `stable` de ce dépôt et l'exécute : chaque lancement utilise la dernière version
livrée, sans modifier la tâche Cloutik.

- Le routeur doit avoir un accès HTTPS à `raw.githubusercontent.com`.
- Le certificat est vérifié en RouterOS 7. RouterOS 6 n'a pas de magasin d'autorités de certification, il n'est donc
  pas vérifié.
- Les messages vont dans le journal du routeur avec le préfixe `loader:`.

## Branches

- `main` : travail en cours, jamais utilisée par les chargeurs.
- `stable` : version livrée, lue par les chargeurs. Elle n'avance que sur un commit de `main` testé.
