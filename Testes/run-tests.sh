#!/bin/bash
# Suíte de testes do EstudaPDF que roda sem Mac (Linux ou macOS).
#
#   ./Testes/run-tests.sh [caminho-do-zip-final]
#
# 1. `swiftc -parse` em todos os arquivos Swift do app e do harness
#    (sintaxe; não substitui o build com SwiftUI/PDFKit no Xcode).
# 2. Compila e executa os testes de lógica pura (Testes/main.swift junto
#    com Models.swift, StudyLogic.swift, SpacedRepetition.swift e
#    Markdown.swift e LaTeX.swift reais),
#    em -Onone e em -O, com typecheck -warnings-as-errors nos arquivos puros.
# 3. bash -n + shellcheck (se houver) nos scripts e teste de argumentos.
# 4. Se um zip for passado, confere integridade e conteúdo esperado.
set -euo pipefail

cd "$(dirname "$0")/.."

SWIFTC="${SWIFTC:-}"
if [ -z "$SWIFTC" ]; then
  if command -v swiftc >/dev/null 2>&1; then
    SWIFTC="$(command -v swiftc)"
  elif [ -x /opt/swift-6.4.3/usr/bin/swiftc ]; then
    SWIFTC=/opt/swift-6.4.3/usr/bin/swiftc
  else
    echo "Erro: swiftc não encontrado. Instale a toolchain Swift ou defina SWIFTC."
    exit 1
  fi
fi
echo "swiftc: $SWIFTC"
"$SWIFTC" --version

echo ""
echo "== Parse de sintaxe (Swift 5) =="
for file in Sources/EstudaPDF/*.swift Testes/main.swift; do
  "$SWIFTC" -parse -swift-version 5 "$file"
  echo "parse ok: $file"
done

echo ""
echo "== Typecheck da lógica pura (warnings como erros) =="
"$SWIFTC" -swift-version 5 -warnings-as-errors -typecheck \
  Sources/EstudaPDF/Models.swift \
  Sources/EstudaPDF/StudyLogic.swift \
  Sources/EstudaPDF/SpacedRepetition.swift \
  Sources/EstudaPDF/Markdown.swift \
  Sources/EstudaPDF/LaTeX.swift
echo "typecheck ok"

for opt in -Onone -O; do
  echo ""
  echo "== Testes de lógica pura ($opt) =="
  TEST_BIN="$(mktemp -d)/estudapdf-logic-tests"
  "$SWIFTC" -swift-version 5 "$opt" \
    Sources/EstudaPDF/Models.swift \
    Sources/EstudaPDF/StudyLogic.swift \
    Sources/EstudaPDF/SpacedRepetition.swift \
    Sources/EstudaPDF/Markdown.swift \
    Sources/EstudaPDF/LaTeX.swift \
    Testes/main.swift \
    -o "$TEST_BIN"
  "$TEST_BIN"
done

echo ""
echo "== criar-app.sh =="
bash -n criar-app.sh
bash -n Testes/run-tests.sh
echo "bash -n ok (criar-app.sh e run-tests.sh)"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck criar-app.sh Testes/run-tests.sh
  echo "shellcheck ok"
else
  echo "shellcheck não instalado; pulando"
fi

# Argumento inválido e argumentos demais devem falhar com uso, sem compilar.
# Chama via bash e exige o código exato do erro de argumento (1): sem isso,
# um "Permission denied" (126, arquivo sem +x no git) passava como rejeição
# sem exercitar o script.
set +e
bash ./criar-app.sh errado >/dev/null 2>&1
code=$?
set -e
if [ "$code" -ne 1 ]; then
  echo "FALHOU: criar-app.sh errado saiu com $code, esperado 1"
  exit 1
fi
echo "argumento inválido rejeitado (código 1)"
set +e
bash ./criar-app.sh instalar extra >/dev/null 2>&1
code=$?
set -e
if [ "$code" -ne 1 ]; then
  echo "FALHOU: criar-app.sh com argumentos demais saiu com $code, esperado 1"
  exit 1
fi
echo "argumentos demais rejeitados (código 1)"

if [ $# -ge 1 ]; then
  echo ""
  echo "== Zip final: $1 =="
  unzip -t "$1" >/dev/null
  echo "unzip -t ok"
  listing="$(unzip -Z1 "$1")"
  for expected in \
    "EstudaPDF/Package.swift" \
    "EstudaPDF/criar-app.sh" \
    "EstudaPDF/README.md" \
    "EstudaPDF/icon.png" \
    "EstudaPDF/.github/workflows/build-macos.yml" \
    "EstudaPDF/Sources/EstudaPDF/Models.swift" \
    "EstudaPDF/Sources/EstudaPDF/StudyLogic.swift" \
    "EstudaPDF/Sources/EstudaPDF/SpacedRepetition.swift" \
    "EstudaPDF/Sources/EstudaPDF/FlashcardsView.swift" \
    "EstudaPDF/Sources/EstudaPDF/Markdown.swift" \
    "EstudaPDF/Sources/EstudaPDF/MarkdownReaderView.swift" \
    "EstudaPDF/Sources/EstudaPDF/LaTeX.swift" \
    "EstudaPDF/Sources/EstudaPDF/MathRendering.swift" \
    "EstudaPDF/Testes/main.swift" \
    "EstudaPDF/Testes/run-tests.sh"; do
    if ! printf '%s\n' "$listing" | grep -qx "$expected"; then
      echo "FALHOU: zip sem $expected"
      exit 1
    fi
    echo "zip contém: $expected"
  done
fi

echo ""
echo "SUÍTE COMPLETA PASSOU"
