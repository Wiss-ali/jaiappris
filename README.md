# Ma Maison

App web familiale (mobile d'abord, en français) pour gérer la maison à plusieurs : courses, menu de la semaine, recettes, papiers (avec photos), budget, abonnements, stock, entretien, liste « À faire ». Comptes e-mail + mot de passe, foyers partagés avec code d'invitation, synchro en direct.

## Contenu du dépôt

| Fichier | Rôle |
|---|---|
| `app/index.html` | L'app complète (un seul fichier HTML : CSS + JS) |
| `supabase/schema.sql` | Tables, fonctions, sécurité (RLS), temps réel et stockage photos |

## Où tourne l'app

| Élément | Valeur |
|---|---|
| Supabase — projet | **ma-maison**, id `iinnhbzrjcehcwljygnz`, région eu-west-3 |
| URL API | `https://iinnhbzrjcehcwljygnz.supabase.co` |
| Netlify — site | **ma-maison-foyer** → https://ma-maison-foyer.netlify.app |

Le site Netlify ne contient qu'un **lanceur** : à chaque ouverture il lit la table `public.app_code`
(`/rest/v1/app_code?select=body&order=part.asc`, clé anon), concatène les morceaux et affiche le résultat.
Il garde une copie dans `localStorage` (`maison-app-code`) pour marcher hors ligne.

**Pour mettre à jour l'app, on modifie la table `app_code` — jamais de redéploiement Netlify**
(l'offre gratuite limite le nombre de mises en ligne).

`app/index.html` = la concaténation exacte de `app_code`. Vérification :

```sql
select md5(string_agg(body,'' order by part)) from public.app_code;
```
doit donner le même résultat que `md5sum app/index.html`.

### Modifier le code en ligne
- Petite modif : `update public.app_code set body = replace(body, $a$ancien$a$, $b$nouveau$b$), updated_at = now() where part = N;`
  (vérifier avant que l'ancien texte n'apparaît qu'une fois).
- Toujours revérifier l'empreinte md5 et que le JavaScript reste valide : une erreur = page blanche pour toute la famille.

## Structure du code
- `S` = données du foyer par collection ; `put(col,id,data)` / `del(col,id)` écrivent dans `entries`.
- `VIEWS`, `RENDER`, `FAB`, `SUB` = écrans ; `ACT` = actions (attributs `data-a`) ; `form({...})` = feuilles de saisie.
- Design : style « verre liquide » (iOS 26), titres en Bricolage Grotesque, tuiles bento colorées, animations douces (`main.enter`).
- Tâches : `rep` (d1, d2, w1, m1) = habitude ; cocher crée une copie « faite » (`habitOf`) et avance la date (`nextRep`).
- En-têtes : `SCENES.svg(clé)` dessine une « boîte en papier découpé » (shadow box) en SVG : fond lumineux, 5 cadres en tunnel, décors découpés dans les couches et posés sur leur bord ; titre dans une étiquette `.tag` en verre dépoli.
- Scanner : `openScanner` (caméra + cadre A4/Carte/Ticket, filtre document) et `pdfFromJpegs` (PDF fait maison) ; PDF rangés dans `data.photos` (.pdf).
- Recettes › Découvrir : TheMealDB (API gratuite, clé de test « 1 »), chargée à la demande ; `ING_FR`/`MEAS` traduisent ingrédients et mesures ; recettes ajoutées gardent `img` et `src: mdb:<id>`.
- Recettes › Découvrir › En français : jeu de données METRO France (data.gouv.fr, Licence Ouverte), chargé à la demande, filtré sans porc ni alcool (`metOk`), quantités recalculées (`scaleQ`).
- Recettes › Découvrir › France : photos d'illustration Wikimedia Commons choisies à l'avance (table `metro_img`, id METRO → miniature + auteur), sinon carte emoji.
- Recettes › Découvrir › Partage : recettes publiées par les foyers (table `shared_recipes`, j'aime dans `shared_likes`). Tout passe par des fonctions serveur : `share_recipe`, `toggle_like`, `report_recipe`, `delete_shared`, `restore_shared` (admin), `am_admin`. Photos dans le bucket privé `shared` (`<id utilisateur>/<uuid>.jpg`, JPEG 1 Mo max, réduites à 1200 px dans le navigateur, ce qui efface les données GPS).
- Photos du carnet : champ `photo` d'une recette = chemin dans le bucket privé `papers` du foyer (comme les papiers). Une recette partagée garde `sharedId` → bouton « Annuler le partage » ; une recette prise dans « Partage » reçoit une copie de la photo.
- Import par lien : fonction Supabase `import-recipe` (supabase/functions/import-recipe) qui lit le JSON-LD schema.org/Recipe ; réservée aux utilisateurs connectés.
- Agenda : `agenda(jour)` réunit tâches, papiers à payer (rappel `remind`, 3 jours avant par défaut, `0` = jamais) et abonnements (si `remind` choisi ; `tickSub` note `doneFor` = échéance du mois). Accueil : 7 jours qu'on fait glisser (`.pager`). Tâches : `remind` = jours avant la date où elle apparaît aujourd'hui.
- `form()` : champ `{type:'more',label,fields}` = options repliées (`<details class="moreopt">`).
- `sw(col,id,html)` = ligne qu'on peut glisser vers la gauche pour la supprimer.
- Photos des papiers : bucket Storage privé `papers`, chemin `<id foyer>/<id>.jpg`, images réduites à 1600 px (JPEG ~70 %) avant envoi ; liste des chemins dans `data.photos`.

## Réglages Supabase Auth (faits à la main)
- « Confirm email » désactivé.
- Site URL = `https://ma-maison-foyer.netlify.app`.

## Sécurité
- **Base** : RLS sur toutes les tables, droits minimaux (rien pour les visiteurs non connectés), seules colonnes modifiables = nom du foyer et prénom, auteur des données forcé côté serveur, 256 Ko max par donnée.
- **Invitations** : 8 essais de code ratés par heure maximum ; 5 foyers maximum par personne.
- **Nouveaux foyers** : créer un foyer demande le code d'accès de l'administrateur (affiché dans « Mon foyer » pour lui seul, modifiable) ; rejoindre un foyer existant ne demande que son code d'invitation.
- **Fichiers** : bucket privé `papers`, accès limité aux membres du foyer, 8 Mo max, images/PDF seulement.
- **App** : politique CSP (scripts et serveurs autorisés listés), bibliothèque Supabase figée en 2.119.0 avec empreinte SRI, liens externes filtrés (http/https), mots de passe de 8 caractères minimum.
- **Partage** : réservé aux membres d'un foyer ; mots interdits et liens refusés côté serveur (`private.is_clean`, liste modifiable dans `private.bad_words`) ; 10 partages par jour et 60 photos par personne ; recette masquée après 3 signalements (tout de suite si l'administrateur signale) ; l'administrateur peut supprimer ou remettre en ligne ; photo d'une recette masquée inaccessible.
- **Relais `import-recipe`** : réservé aux utilisateurs connectés, refuse les adresses internes (y compris après redirection), 12 s et 4 Mo maximum.
- **À régler dans le tableau de bord Supabase** (Authentication) : longueur minimale du mot de passe à 8, protection contre les mots de passe divulgués (si disponible sur l'offre).

## Idées pas encore faites
- Bouton « Installer l'app » / aide « Sur l'écran d'accueil ».
