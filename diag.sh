#!/bin/bash

# Détermination du chemin absolu du script pour éviter les conflits de répertoire courant
# On récupère le dossier contenant le script, quel que soit l'endroit d'où il est lancé
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Détermination du mode d'appel
# EUID = 0 signifie qu'on est déjà root
if [ "$EUID" -eq 0 ]; then
  # On est déjà root : pas besoin de préfixer les commandes par sudo
  SUDO_CMD=""
  # On récupère le "vrai" utilisateur (celui qui a fait le sudo), sinon $USER par défaut
  REAL_USER="${SUDO_USER:-$USER}"
else
  # On n'est pas root : on utilisera sudo en mode non interactif (-n = ne demande pas de mot de passe)
  SUDO_CMD="sudo -n"
  # L'utilisateur réel est simplement l'utilisateur courant
  REAL_USER="$USER"
fi

# ==========================================
# VERIFICATION ET CORRECTION DES DEPENDANCES LOCALES
# ==========================================
# Chemin attendu de la librairie JS utilisée pour les captures d'écran
JS_FILE="$SCRIPT_DIR/html-to-image.min.js"

# Si le fichier JS attendu n'existe pas...
if [ ! -f "$JS_FILE" ]; then
  # ...on cherche un fichier renommé par erreur en .txt (cas fréquent lors d'un téléchargement manuel)
  POTENTIAL_TXT=$(ls "$SCRIPT_DIR"/html-to-image*.txt 2>/dev/null | head -n 1)
  # Si on a trouvé un tel fichier .txt candidat
  if [ -n "$POTENTIAL_TXT" ]; then
    # On informe l'utilisateur en jaune que l'on va corriger l'extension
    echo -e "\e[33m[!] J'ai trouvé '$(basename "$POTENTIAL_TXT")'. Je le renomme en 'html-to-image.min.js'...\e[0m"
    # On renomme le fichier .txt en .js pour qu'il soit reconnu
    mv "$POTENTIAL_TXT" "$JS_FILE"
  fi
fi

# Si le fichier JS existe maintenant (soit déjà présent, soit renommé ci-dessus)
if [ -f "$JS_FILE" ]; then
  # On lit les 10 premiers caractères du fichier pour vérifier son contenu
  FIRST_CHARS=$(head -c 10 "$JS_FILE")
  # Si ces caractères contiennent un "<", c'est probablement une page HTML et non du JS brut
  if [[ "$FIRST_CHARS" == *"<"* ]]; then
    # On affiche un message d'erreur en rouge
    echo -e "\e[31m[!] ERREUR DE TÉLÉCHARGEMENT :\e[0m"
    # On explique le problème à l'utilisateur
    echo "Le fichier 'html-to-image.min.js' contient du code HTML (tu as probablement enregistré une page web au lieu du code JavaScript brut !)"
    # On donne la marche à suivre pour corriger le problème
    echo "Pour corriger cela, sur un PC avec internet :"
    echo "1. Va sur : https://cdnjs.cloudflare.com/ajax/libs/html-to-image/1.11.11/html-to-image.min.js"
    echo "2. Fais un clic-droit n'importe où sur la page -> 'Enregistrer sous' pour télécharger le fichier brut."
    echo "3. Remplace celui de ta clé USB."
    echo "--------------------------------------------------------"
  else
    # Le fichier semble correct : on ajuste ses permissions (lecture/écriture pour le propriétaire, lecture pour les autres)
    $SUDO_CMD chmod 644 "$JS_FILE" 2>/dev/null
    # On s'assure que le fichier appartient bien à l'utilisateur réel (pas à root)
    $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$JS_FILE" 2>/dev/null
  fi
else
  # Le fichier JS est totalement absent : on prévient l'utilisateur en rouge
  echo -e "\e[31m[!] ERREUR : Le fichier 'html-to-image.min.js' est ABSENT de ton dossier : $SCRIPT_DIR\e[0m"
  # On rappelle où il doit être placé
  echo "Il doit être impérativement placé à côté de diag.html."
  echo "--------------------------------------------------------"
fi

# On définit un "trap" qui s'exécute automatiquement à la sortie du script (EXIT)
# Il tue les processus en arrière-plan lancés par le script et nettoie les fichiers temporaires générés
trap '$SUDO_CMD kill $MONITOR_PID $LIBINPUT_PID 2>/dev/null; kill $WATCHER_PID 2>/dev/null; rm "$SCRIPT_DIR/diag_data.js" "$SCRIPT_DIR/usb_status.js" "$SCRIPT_DIR/erase_status.js" "$SCRIPT_DIR/f11_status.js" "$SCRIPT_DIR/battery_status.js" "/tmp/usb_events.log" 2>/dev/null; clear; echo "Diagnostic terminé."' EXIT

# ==========================================
# 1. INFOS SYSTÈME
# ==========================================
# On récupère le numéro de série de la machine via dmidecode
SERIAL_RAW=$($SUDO_CMD dmidecode -s system-serial-number 2>/dev/null)
# On nettoie ce numéro de série pour ne garder que des caractères sûrs (alphanumériques, tiret, underscore), limité à 50 caractères
SERIAL=$(echo "$SERIAL_RAW" | tr -dc 'a-zA-Z0-9_-' | head -c 50)
# Si le numéro de série est vide après nettoyage, on met une valeur par défaut
[ -z "$SERIAL" ] && SERIAL="Inconnu"

# On récupère le modèle matériel via hostnamectl (ligne "Hardware Model"), en forçant la locale en anglais pour un format stable
MODEL=$(LC_ALL=C hostnamectl | grep -i "Hardware Model" | cut -d: -f2 | xargs)
# Si hostnamectl n'a rien donné, on se rabat sur le fichier système DMI product_name
[ -z "$MODEL" ] && MODEL=$(cat /sys/class/dmi/id/product_name 2>/dev/null | xargs)

# Calcul du pourcentage de santé de la batterie (capacité pleine actuelle / capacité pleine de conception)
BATTERY=$(for f in charge energy; do
  # On essaie successivement les fichiers "charge_full" et "energy_full" selon ce que le système expose
  paste /sys/class/power_supply/BAT*/${f}_full /sys/class/power_supply/BAT*/${f}_full_design 2>/dev/null
done | awk 'NF{print "BAT0 : "int($1/$2*100)"%"; exit}') # on calcule le pourcentage et on s'arrête au premier résultat valide
# Liste des 3 premiers réseaux Wi-Fi visibles, dédupliqués et triés, sans les lignes vides
WIFI=$(nmcli -t -f ssid device wifi list | grep -v '^$' | sort -u | head -3)
# Quantité de RAM totale, affichée de façon lisible (ex: "16G")
RAM=$(free -h | awk '/^Mem:/ {print $2}')

# ==========================================
# 2. TEST AUDIO (Démute automatique et volume à 65%)
# ==========================================
# Commande universelle de demute (PipeWire / ALSA / PulseAudio)
# On tente de démuter via PipeWire (wpctl)
wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 2>/dev/null
# On tente aussi de démuter via PulseAudio (pactl), au cas où PipeWire ne serait pas utilisé
pactl set-sink-mute @DEFAULT_SINK@ false 2>/dev/null
# On tente enfin de démuter via ALSA (amixer), pour les systèmes plus anciens
amixer set Master unmute 2>/dev/null

# Forcer le volume à 65% (selon le gestionnaire audio actif)
# Réglage du volume via PipeWire, notation décimale (0.65)
wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.65 2>/dev/null
# Réglage du volume via PipeWire, notation pourcentage (65%) - redondant mais garde la compatibilité
wpctl set-volume @DEFAULT_AUDIO_SINK@ 65% 2>/dev/null
# Réglage du volume via PulseAudio
pactl set-sink-volume @DEFAULT_SINK@ 65% 2>/dev/null
# Réglage du volume via ALSA
amixer set Master 65% 2>/dev/null

# (Le lancement du test de son a été déplacé dans la boucle de surveillance via un bouton)

# ==========================================
# 3. GESTION DES DISQUES
# ==========================================
# On identifie la partition racine (celle montée sur "/")
ROOT_PARTITION=$(df / | awk 'NR==2{print $1}')
# On remonte de la partition racine vers le disque physique parent (ex: sda1 -> sda)
ROOT_DISK=$(lsblk -no PKNAME "$ROOT_PARTITION")
# Si lsblk n'a pas trouvé de disque parent, on utilise directement le nom de la partition comme fallback
[ -z "$ROOT_DISK" ] && ROOT_DISK=$(basename "$ROOT_PARTITION")

# On liste tous les disques (chemin, taille, modèle), en excluant les disques zram et le disque système
mapfile -t L < <(lsblk -dpno NAME,SIZE,MODEL | grep -Ev "zram|$ROOT_DISK")

# Initialisation des variables qui vont accumuler les infos disques (texte lisible + tableau JS)
DISK_INFO=""
JS_DISKS=""
# On parcourt chaque disque trouvé par son index dans le tableau L
for i in "${!L[@]}"; do
  # On découpe la ligne en 3 variables : chemin, taille, modèle
  read -r disk_path disk_size disk_model <<<"${L[i]}"

  # On nettoie le nom du modèle en retirant les mots qui ressemblent à des numéros de série
  # (mélange de lettres ET de chiffres = probablement pas un vrai nom de modèle)
  clean_model=""
  for word in $disk_model; do
    # Si le mot contient à la fois une lettre et un chiffre, on le considère comme un numéro de série et on le saute
    if [[ "$word" =~ [A-Za-z] ]] && [[ "$word" =~ [0-9] ]]; then
      continue
    fi
    # Sinon on garde le mot dans le nom nettoyé
    clean_model+="$word "
  done
  # On retire l'espace final du nom nettoyé
  clean_model="${clean_model% }"
  # Si le nettoyage a tout supprimé, on revient au modèle brut d'origine
  [ -z "$clean_model" ] && clean_model="$disk_model"

  # On construit une ligne lisible pour ce disque et on l'ajoute à DISK_INFO
  cleaned_line="$disk_path $disk_size $clean_model"
  DISK_INFO+="$cleaned_line"$'\n'
  # On construit également un objet JavaScript équivalent pour l'interface web
  JS_DISKS+="{ path: '$disk_path', size: '$disk_size', model: '$clean_model' }, "
done
# On retire la virgule finale superflue du tableau JS
JS_DISKS="${JS_DISKS%, }"

# ==========================================
# 4. INTERFACE WEB & SAUVEGARDE BASH
# ==========================================
# On génère un fichier JavaScript contenant toutes les infos système collectées,
# qui sera chargé par la page HTML (diag.html) pour afficher les données
cat <<EOF >"$SCRIPT_DIR/diag_data.js"
window.diagData = { 
  serial: \`$SERIAL_RAW\`, 
  model: \`$MODEL\`,
  battery: \`$BATTERY\`, 
  wifi: \`$WIFI\`, 
  ram: \`$RAM\`, 
  disksList: [ $JS_DISKS ],
  eraseStatus: "Aucun"
};
EOF
# On s'assure que ce fichier généré appartient à l'utilisateur réel, pas à root
$SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/diag_data.js" 2>/dev/null

# ==========================================
# GESTION DES REPERTOIRES DU VRAI UTILISATEUR
# ==========================================
# On récupère le dossier personnel (home) du vrai utilisateur via la base des comptes système
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
# Si non trouvé, on suppose un chemin standard /home/<utilisateur>
[ -z "$REAL_HOME" ] && REAL_HOME="/home/$REAL_USER"

# Si la commande xdg-user-dir est disponible, on l'utilise pour trouver le vrai dossier "Téléchargements"
if command -v xdg-user-dir &>/dev/null; then
  # On exécute la commande en tant que l'utilisateur réel (pas root) pour avoir le bon résultat
  DOWNLOAD_DIR=$(sudo -u "$REAL_USER" xdg-user-dir DOWNLOAD 2>/dev/null)
fi

# Si xdg-user-dir n'a rien donné, ou a renvoyé le dossier home lui-même (résultat invalide)
if [ -z "$DOWNLOAD_DIR" ] || [ "$DOWNLOAD_DIR" == "$REAL_HOME" ]; then
  # On teste d'abord le nom français du dossier téléchargements
  if [ -d "$REAL_HOME/Téléchargements" ]; then
    DOWNLOAD_DIR="$REAL_HOME/Téléchargements"
  else
    # Sinon on utilise le nom anglais par défaut
    DOWNLOAD_DIR="$REAL_HOME/Downloads"
  fi
fi
# On crée le dossier de téléchargements s'il n'existe pas encore
mkdir -p "$DOWNLOAD_DIR"
# On s'assure qu'il appartient au bon utilisateur
chown "$REAL_USER":"$REAL_USER" "$DOWNLOAD_DIR" 2>/dev/null

# On supprime l'ancien fichier de log des événements USB s'il existe
rm -f "/tmp/usb_events.log" 2>/dev/null
# On crée un fichier de log vide pour les futurs événements USB
touch "/tmp/usb_events.log"

# Fonction qui régénère le fichier JS listant les 10 derniers événements USB détectés
generate_usb_js() {
  # On commence le fichier JS par l'ouverture du tableau
  echo "window.usbEvents = [" >"$SCRIPT_DIR/usb_status.js"
  # Si le fichier de log existe
  if [ -f "/tmp/usb_events.log" ]; then
    # On prend les 10 dernières lignes du log, chacune au format type|port|heure|id
    tail -n 10 /tmp/usb_events.log | awk '!seen[$0]++' | while IFS='|' read -r type port time id; do
      # On ignore les lignes vides
      [ -z "$type" ] && continue
      # On ajoute une entrée d'objet JS correspondant à cet événement
      echo "  { type: '$type', port: '$port', time: '$time', id: $id }," >>"$SCRIPT_DIR/usb_status.js"
    done
  fi
  # On ferme le tableau JS
  echo "];" >>"$SCRIPT_DIR/usb_status.js"
  # On corrige le propriétaire du fichier généré
  $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/usb_status.js" 2>/dev/null
}
# Premier appel de la fonction pour initialiser le fichier (liste vide au départ)
generate_usb_js

# On lit l'état initial de la batterie (capacité en %) au démarrage du script
BAT_C_INIT=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -n 1)
# On lit le statut initial de la batterie (charge/décharge)
BAT_S_INIT=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -n 1)
# Indicateur initial : est-ce que le secteur (alimentation externe) est branché ?
AC_ONLINE_INIT=0
# On parcourt toutes les sources d'alimentation possibles
for ac in /sys/class/power_supply/*/online; do
  # Si le fichier existe et indique "1" (en ligne), on marque l'alimentation comme branchée
  if [ -f "$ac" ] && [ "$(cat "$ac" 2>/dev/null)" = "1" ]; then
    AC_ONLINE_INIT=1
    break
  fi
done
# On écrit ces valeurs initiales dans un fichier JS lu par la page web
echo "window.batteryLive = { current: '${BAT_C_INIT:-N/A}', status: '${BAT_S_INIT:-Discharging}', acOnline: $AC_ONLINE_INIT };" >"$SCRIPT_DIR/battery_status.js"
# On corrige le propriétaire du fichier généré
$SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/battery_status.js" 2>/dev/null

# On initialise le fichier JS de statut d'effacement disque à l'état "init" (aucune action en cours)
echo "window.eraseStatus = { action: 'init', disk: 'N/A', time: $(date +%s%3N) };" >"$SCRIPT_DIR/erase_status.js"
# On corrige le propriétaire du fichier
$SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/erase_status.js" 2>/dev/null

# On initialise le fichier JS de l'événement F11 (touche jamais pressée pour l'instant, time=0)
echo "window.f11Event = { time: 0 };" >"$SCRIPT_DIR/f11_status.js"
# On corrige le propriétaire du fichier
$SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/f11_status.js" 2>/dev/null

# Tâche de fond principale
# On lance un sous-shell en arrière-plan (parenthèses + &) qui boucle indéfiniment
(
  while true; do
    # 1. EFFACEMENT DISQUE
    # On cherche un fichier déclencheur "erase_trigger*.txt" dans le dossier de téléchargements
    ERASE_FILE=$(ls "$DOWNLOAD_DIR"/erase_trigger*.txt 2>/dev/null | head -n 1)
    # Si un tel fichier existe, cela signifie qu'une demande d'effacement a été faite depuis l'interface web
    if [ -n "$ERASE_FILE" ]; then
      # On lit la première ligne du fichier, qui doit contenir le chemin du disque à effacer
      read -r disk_to_erase <"$ERASE_FILE"
      # On nettoie la valeur lue (retrait des retours à la ligne et espaces)
      disk_to_erase=$(echo "$disk_to_erase" | tr -d '\r\n[:space:]')
      # On supprime le(s) fichier(s) déclencheur(s) pour ne pas relancer l'action en boucle
      rm -f "$DOWNLOAD_DIR"/erase_trigger*.txt 2>/dev/null

      # Sécurité : on vérifie que le disque demandé fait bien partie de la liste des disques détectés au départ
      # (empêche d'effacer n'importe quel périphérique arbitraire, notamment le disque système)
      is_valid_disk=false
      for d in "${L[@]}"; do
        path="${d%% *}"
        if [ "$path" = "$disk_to_erase" ]; then
          is_valid_disk=true
          break
        fi
      done

      # Si le disque est bien dans la liste autorisée
      if [ "$is_valid_disk" = true ]; then
        # On indique dans le fichier JS que l'effacement est en cours
        echo "window.eraseStatus = { action: 'erasing', disk: '$disk_to_erase', time: $(date +%s%3N) };" >"$SCRIPT_DIR/erase_status.js"
        $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/erase_status.js" 2>/dev/null

        # On efface les signatures de systèmes de fichiers/partitions sur le disque
        $SUDO_CMD wipefs -a "$disk_to_erase" &>/dev/null
        # On écrit des zéros sur les 10 premiers Mo du disque (efface la table de partitions et le début des données)
        $SUDO_CMD dd if=/dev/zero of="$disk_to_erase" bs=1M count=10 status=none

        # On indique dans le fichier JS que l'effacement s'est terminé avec succès
        echo "window.eraseStatus = { action: 'success', disk: '$disk_to_erase', time: $(date +%s%3N) };" >"$SCRIPT_DIR/erase_status.js"
        $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/erase_status.js" 2>/dev/null
      else
        # Le disque demandé n'est pas autorisé : on refuse et on l'indique via le fichier JS
        echo "window.eraseStatus = { action: 'error', message: 'Disque non autorisé', time: $(date +%s%3N) };" >"$SCRIPT_DIR/erase_status.js"
        $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/erase_status.js" 2>/dev/null
      fi
    fi

    # 1.5 TEST AUDIO À LA DEMANDE
    # On cherche un fichier déclencheur "audio_trigger*.txt" indiquant une demande de test son depuis l'interface
    AUDIO_FILE=$(ls "$DOWNLOAD_DIR"/audio_trigger*.txt 2>/dev/null | head -n 1)
    if [ -n "$AUDIO_FILE" ]; then
      # On supprime le déclencheur pour éviter de relancer le test en boucle
      rm -f "$DOWNLOAD_DIR"/audio_trigger*.txt 2>/dev/null
      # On tue un éventuel test audio déjà en cours
      killall speaker-test 2>/dev/null
      # On lance un nouveau test audio (2 canaux, son wav, une seule répétition) en arrière-plan
      speaker-test -c 2 -t wav -l 1 &>/dev/null &
    fi

    # 2. SCREENSHOT
    # On cherche un fichier de capture d'écran nommé "preuve_<numéro de série>*.png" déposé par le navigateur
    SCREENSHOT_FILE=$(ls "$DOWNLOAD_DIR"/preuve_${SERIAL}*.png 2>/dev/null | head -n 1)
    if [ -n "$SCREENSHOT_FILE" ]; then
      # On attend 1.5s pour laisser le temps au fichier d'être complètement écrit sur le disque
      sleep 1.5
      # Si une clé USB nommée "PARTAGE" est montée, on y déplace la preuve (capture d'écran)
      if [ -d "/run/media/diag/PARTAGE" ]; then
        mv "$SCREENSHOT_FILE" "/run/media/diag/PARTAGE/${SERIAL}.png"
        echo -e "\e[32m[✓] Preuve sauvegardée : /run/media/diag/PARTAGE/${SERIAL}.png\e[0m"
      else
        # Sinon, on la laisse dans le dossier de téléchargements local avec un nom indiquant l'absence de clé
        mv "$SCREENSHOT_FILE" "$DOWNLOAD_DIR/${SERIAL}_sans_cle.png"
        echo -e "\e[31m[!] Clé PARTAGE absente. Preuve sauvegardée dans $DOWNLOAD_DIR.\e[0m"
      fi

      # On supprime les éventuels fichiers de capture résiduels
      rm -f "$DOWNLOAD_DIR"/preuve_${SERIAL}*.png 2>/dev/null
      # On informe que la preuve est sauvegardée et que l'extinction va suivre
      echo "Preuve sauvegardée. Extinction du système en cours..."
      # On éteint la machine : c'est la fin normale du processus de diagnostic
      systemctl poweroff
      # On sort de la boucle/sous-shell (ne devrait normalement jamais être atteint après poweroff)
      exit 0
    fi

    # 3. BATTERIE TEMPS REEL
    # On relit en continu la capacité batterie actuelle...
    BAT_C=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -n 1)
    # ...et son statut (charge/décharge)
    BAT_S=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -n 1)
    # Valeurs par défaut si rien n'est trouvé
    [ -z "$BAT_C" ] && BAT_C="N/A"
    [ -z "$BAT_S" ] && BAT_S="Discharging"

    # On revérifie si l'alimentation secteur est branchée
    AC_ONLINE=0
    for ac in /sys/class/power_supply/*/online; do
      if [ -f "$ac" ] && [ "$(cat "$ac" 2>/dev/null)" = "1" ]; then
        AC_ONLINE=1
        break
      fi
    done

    # On met à jour le fichier JS de statut batterie, lu en continu par la page web
    echo "window.batteryLive = { current: '$BAT_C', status: '$BAT_S', acOnline: $AC_ONLINE };" >"$SCRIPT_DIR/battery_status.js"
    $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/battery_status.js" 2>/dev/null

    # On attend 1 seconde avant le prochain passage de la boucle
    sleep 1
  done
) &
# On mémorise le PID de ce sous-shell en arrière-plan pour pouvoir l'arrêter proprement en fin de script
WATCHER_PID=$!

# ==========================================
# 5. SURVEILLANCE USB, TYPE-C ET ALIM
# ==========================================
# Deuxième sous-shell en arrière-plan, dédié à la détection des branchements USB/Type-C/secteur
(
  # Index utilisé pour numéroter les ports détectés
  PORT_INDEX=0
  # Horodatage du dernier déclenchement, pour éviter les doublons trop rapprochés
  LAST_TRIGGER_TIME=0

  # Tableau associatif qui mémorise les périphériques USB déjà connus au démarrage
  declare -A KNOWN_USB
  for dev in /sys/bus/usb/devices/*; do
    [ -e "$dev" ] || continue
    name=$(basename "$dev")
    # On ne garde que les vrais périphériques (on exclut les interfaces internes du type "1-1:1.0" et les racines "usb1", "usb2"...)
    if [[ "$name" != *":"* ]] && [[ "$name" != usb[0-9]* ]]; then
      KNOWN_USB["$name"]=1
    fi
  done

  # Tableau associatif qui mémorise les connecteurs USB Type-C déjà connus (partenaires branchés)
  declare -A KNOWN_TYPEC
  if [ -d "/sys/class/typec" ]; then
    for partner in /sys/class/typec/*partner* /sys/class/typec/*/*partner*; do
      [ -e "$partner" ] || continue
      name=$(basename "$partner")
      KNOWN_TYPEC["$name"]=1
    done
  fi

  # Tableau associatif qui mémorise l'état "online" (branché/débranché) de chaque source d'alimentation
  declare -A POWER_STATES
  for psy in /sys/class/power_supply/*; do
    [ -d "$psy" ] || continue
    psy_name=$(basename "$psy")
    if [ -f "$psy/online" ]; then
      POWER_STATES["$psy_name"]=$(cat "$psy/online" 2>/dev/null)
    fi
  done

  # Fonction appelée à chaque nouvelle détection (USB, Type-C, ou alimentation) pour enregistrer l'événement
  trigger_new_port() {
    # Horodatage actuel en millisecondes
    CURRENT_TIME=$(date +%s%3N)
    # Écart de temps depuis le dernier déclenchement
    TIME_DIFF=$((CURRENT_TIME - LAST_TRIGGER_TIME))

    # On ne déclenche que si c'est le premier événement, ou si au moins 1500ms se sont écoulées
    # (anti-rebond pour éviter de compter plusieurs fois le même branchement)
    if [ $LAST_TRIGGER_TIME -eq 0 ] || [ $TIME_DIFF -ge 1500 ]; then
      # On ajoute une ligne au journal des événements USB : type|port|heure|id
      echo "USB|$PORT_INDEX|$(date +%H:%M:%S)|$PORT_INDEX" >>"/tmp/usb_events.log"
      # On régénère immédiatement le fichier JS correspondant pour que la page web soit à jour
      generate_usb_js
      # On incrémente le compteur de ports détectés
      PORT_INDEX=$((PORT_INDEX + 1))
      # On met à jour l'horodatage du dernier déclenchement
      LAST_TRIGGER_TIME=$CURRENT_TIME
    fi
  }

  # Boucle infinie de surveillance
  while true; do
    # --- Détection des périphériques USB classiques ---
    declare -A CURRENT_USB
    for dev in /sys/bus/usb/devices/*; do
      [ -e "$dev" ] || continue
      name=$(basename "$dev")
      if [[ "$name" != *":"* ]] && [[ "$name" != usb[0-9]* ]]; then
        CURRENT_USB["$name"]=1
        # Si ce périphérique n'était pas connu avant, c'est un nouveau branchement
        if [ -z "${KNOWN_USB["$name"]}" ]; then
          trigger_new_port
          KNOWN_USB["$name"]=1
        fi
      fi
    done
    # On retire de la liste des connus les périphériques qui ont été débranchés
    for name in "${!KNOWN_USB[@]}"; do
      if [ -z "${CURRENT_USB["$name"]}" ]; then
        unset KNOWN_USB["$name"]
      fi
    done

    # --- Détection des connecteurs USB Type-C ---
    declare -A CURRENT_TYPEC
    if [ -d "/sys/class/typec" ]; then
      for partner in /sys/class/typec/*partner* /sys/class/typec/*/*partner*; do
        [ -e "$partner" ] || continue
        name=$(basename "$partner")
        CURRENT_TYPEC["$name"]=1
        # Nouveau partenaire Type-C détecté = nouveau branchement
        if [ -z "${KNOWN_TYPEC["$name"]}" ]; then
          trigger_new_port
          KNOWN_TYPEC["$name"]=1
        fi
      done
    fi
    # On retire les connecteurs Type-C qui ne sont plus présents
    for name in "${!KNOWN_TYPEC[@]}"; do
      if [ -z "${CURRENT_TYPEC["$name"]}" ]; then
        unset KNOWN_TYPEC["$name"]
      fi
    done

    # --- Détection du branchement secteur (alimentation) ---
    for psy in /sys/class/power_supply/*; do
      [ -d "$psy" ] || continue
      psy_name=$(basename "$psy")
      if [ -f "$psy/online" ]; then
        current_state=$(cat "$psy/online" 2>/dev/null)
        prev_state="${POWER_STATES["$psy_name"]}"

        # Si l'état passe de "débranché" (ou inconnu) à "branché", on déclenche un événement
        if [ "$current_state" = "1" ] && { [ "$prev_state" = "0" ] || [ -z "$prev_state" ]; }; then
          trigger_new_port
        fi
        # On met à jour l'état mémorisé pour la prochaine itération
        POWER_STATES["$psy_name"]="$current_state"
      fi
    done

    # Pause courte (200ms) avant de reboucler, pour une détection quasi temps réel sans surcharger le CPU
    sleep 0.2
  done
) &
# On mémorise le PID de ce deuxième sous-shell de surveillance
MONITOR_PID=$!

# ==========================================
# 5.bis CONTOURNEMENT F11
# ==========================================
# Si l'outil "libinput" est disponible (permet de lire les événements clavier/souris bas niveau)
if command -v libinput &>/dev/null; then
  (
    # On écoute en continu le flux d'événements d'entrée (nécessite les droits root via $SUDO_CMD)
    $SUDO_CMD libinput debug-events </dev/null | while read -r line; do
      # On ne réagit qu'à l'appui (pas au relâchement) de la touche F11
      if [[ "$line" == *"KEY_F11"* ]] && [[ "$line" == *"pressed"* ]]; then
        # On enregistre l'horodatage de cet appui dans un fichier JS
        # (utilisé côté page web pour détecter/contrer une tentative de sortie du mode plein écran via F11)
        echo "window.f11Event = { time: $(date +%s%3N) };" >"$SCRIPT_DIR/f11_status.js"
        $SUDO_CMD chown "$REAL_USER":"$REAL_USER" "$SCRIPT_DIR/f11_status.js" 2>/dev/null
      fi
    done
  ) &
  # On mémorise le PID de ce processus d'écoute clavier
  LIBINPUT_PID=$!
fi

# ==========================================
# 6. OUVERTURE DE L'INTERFACE GRAPHIQUE
# ==========================================
# Si le script tourne en root ET a été lancé via sudo par un utilisateur normal
if [ "$EUID" -eq 0 ] && [ -n "$SUDO_USER" ]; then
  # On lance Firefox en mode kiosque (plein écran, sans barre d'adresse) en tant que l'utilisateur réel,
  # en transmettant les variables d'environnement graphique nécessaires (affichage, autorisation X, bus D-Bus)
  sudo -u "$REAL_USER" DISPLAY="$DISPLAY" XAUTHORITY="$XAUTHORITY" DBUS_SESSION_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS" firefox --new-window --kiosk "$SCRIPT_DIR/diag.html"
else
  # Sinon (déjà utilisateur normal, ou pas de sudo impliqué), on lance directement Firefox en mode kiosque
  firefox --new-window --kiosk "$SCRIPT_DIR/diag.html"
fi

# On attend que le premier sous-shell de fond (surveillance batterie/erase/screenshot) se termine
# avant de laisser le script continuer vers le "trap EXIT" qui fera le nettoyage final
wait $WATCHER_PID
