#!/bin/bash
# Compila o EstudaPDF e monta o EstudaPDF.app pronto para usar.
# Uso:
#   ./criar-app.sh           gera o .app na pasta do projeto
#   ./criar-app.sh instalar  gera e copia para ~/Applications (Aplicativos do seu usuário)
set -euo pipefail

cd "$(dirname "$0")"

if [ $# -gt 1 ] || { [ $# -eq 1 ] && [ "$1" != "instalar" ]; }; then
  echo "Uso: ./criar-app.sh [instalar]"
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "Erro: o comando 'swift' não foi encontrado."
  echo "Instale o Xcode pela App Store, abra ele uma vez e tente de novo."
  exit 1
fi

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Erro: o Xcode não está pronto para compilar."
  echo "Abra o Xcode uma vez e aceite a licença, ou rode:"
  echo "  sudo xcodebuild -license accept"
  echo "Se só tiver as Command Line Tools, instale o Xcode completo pela App Store."
  exit 1
fi

echo "Compilando (pode levar um minuto na primeira vez)..."
swift build -c release

APP="EstudaPDF.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/EstudaPDF" "$APP/Contents/MacOS/EstudaPDF"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>EstudaPDF</string>
    <key>CFBundleDisplayName</key>
    <string>EstudaPDF</string>
    <key>CFBundleExecutable</key>
    <string>EstudaPDF</string>
    <key>CFBundleIdentifier</key>
    <string>com.sandro.estudapdf</string>
    <key>CFBundleVersion</key>
    <string>14</string>
    <key>CFBundleShortVersionString</key>
    <string>2.3</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.education</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Documento PDF</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Documento Markdown</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>net.daringfireball.markdown</string>
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>net.daringfireball.markdown</string>
            <key>UTTypeDescription</key>
            <string>Documento Markdown</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>md</string>
                    <string>markdown</string>
                </array>
                <key>public.mime-type</key>
                <string>text/markdown</string>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Ícone: converte o icon.png para .icns usando as ferramentas do macOS.
# Ícone é cosmético: se a conversão falhar, avisa e segue sem derrubar o build.
if [ -f "icon.png" ] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  ICON_TMP="$(mktemp -d)"
  trap 'rm -rf "$ICON_TMP"' EXIT
  ICONSET="$ICON_TMP/AppIcon.iconset"
  mkdir -p "$ICONSET"
  if sips -z 16 16     icon.png --out "$ICONSET/icon_16x16.png" >/dev/null &&
     sips -z 32 32     icon.png --out "$ICONSET/icon_16x16@2x.png" >/dev/null &&
     sips -z 32 32     icon.png --out "$ICONSET/icon_32x32.png" >/dev/null &&
     sips -z 64 64     icon.png --out "$ICONSET/icon_32x32@2x.png" >/dev/null &&
     sips -z 128 128   icon.png --out "$ICONSET/icon_128x128.png" >/dev/null &&
     sips -z 256 256   icon.png --out "$ICONSET/icon_128x128@2x.png" >/dev/null &&
     sips -z 256 256   icon.png --out "$ICONSET/icon_256x256.png" >/dev/null &&
     sips -z 512 512   icon.png --out "$ICONSET/icon_256x256@2x.png" >/dev/null &&
     sips -z 512 512   icon.png --out "$ICONSET/icon_512x512.png" >/dev/null &&
     sips -z 1024 1024 icon.png --out "$ICONSET/icon_512x512@2x.png" >/dev/null &&
     iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    echo "Ícone aplicado."
  else
    echo "Aviso: não consegui gerar o ícone; o app vai com o ícone padrão."
  fi
  rm -rf "$ICON_TMP"
  trap - EXIT
fi

# Assinatura local (ad-hoc), suficiente para rodar no seu próprio Mac.
# Em Apple Silicon, um app sem assinatura válida pode ser bloqueado: se falhar, avisa.
if ! codesign --force --deep --sign - "$APP"; then
  echo "Erro: a assinatura do app falhou. Sem ela o macOS pode bloquear a abertura."
  exit 1
fi

echo ""
echo "Pronto: $APP criado em $(pwd)"

if [ "${1:-}" = "instalar" ]; then
  mkdir -p "$HOME/Applications"
  # Copia para nome temporário e só troca no sucesso: falha no meio não
  # deixa você sem o app que já estava instalado.
  rm -rf "$HOME/Applications/$APP.novo"
  cp -R "$APP" "$HOME/Applications/$APP.novo"
  rm -rf "$HOME/Applications/$APP"
  mv "$HOME/Applications/$APP.novo" "$HOME/Applications/$APP"
  echo "Instalado em ~/Applications/$APP (pasta Aplicativos do seu usuário)"
  echo "Abra pelo Launchpad ou com: open ~/Applications/$APP"
else
  echo "Arraste o $APP para a pasta Aplicativos, ou abra com: open $APP"
fi
