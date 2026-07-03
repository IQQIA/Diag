$destinationFolder = Join-Path $env:USERPROFILE "Desktop\Archives Diag"

# Boucle d'attente : le script attend que la clé soit branchée
$volume = $null
while (-not $volume) {
    $volume = Get-Volume -FileSystemLabel "PARTAGE" -ErrorAction SilentlyContinue
    if (-not $volume) {
        Start-Sleep -Seconds 1
    }
}

$driveLetter = $volume.DriveLetter
$sourcePath = "${driveLetter}:\"

# Recherche uniquement des fichiers .png à la racine de la clé
$pngFiles = Get-ChildItem -Path $sourcePath -Filter *.png -File -ErrorAction SilentlyContinue

if ($pngFiles) {
    try {
        # Crée le dossier "Archives Diag" sur le Bureau s'il n'existe pas encore
        if (-not (Test-Path $destinationFolder)) {
            New-Item -ItemType Directory -Path $destinationFolder -Force | Out-Null
        }
        
        # Déplace les fichiers .png directement dans "Archives Diag"
        Move-Item -Path "$sourcePath*.png" -Destination $destinationFolder -Force
    } catch {
        # En cas d'erreur, le script s'arrête discrètement
    }
}

# Fermeture immédiate de la fenêtre