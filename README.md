# EstudaPDF

App nativo de macOS (SwiftUI + PDFKit) para estudar os PDFs dos cursos no MacBook.
O problema que ele resolve não é abrir PDF — é **estudar**: continuar de onde parou,
registrar o avanço e manter constância.

## O que tem neste MVP

- **Biblioteca** com os cursos, capa (primeira página), total de páginas e % estudado
- **Leitor que reabre exatamente na página onde você parou**
- **Marcar página como estudada** (ou "marcar até aqui") e **registrar exercícios feitos**
- **Marcadores e anotações por página**
- **Busca de texto** dentro do PDF aberto, com navegação entre resultados
  (busca assíncrona, sem travar a tela; mostra no máximo 500 resultados, com "+" quando há mais)
- **Meta diária** de páginas e minutos, **sequência de dias estudados** e **Pomodoro** embutido
  (uma página só conta na meta depois de uns 8 segundos nela — folhear rápido não conta)
- Índice interno do PDF (quando o arquivo tem), zoom e ir para uma página específica

Tudo funciona offline. Nenhum dado sai do seu Mac.

## Requisitos

- Mac com Apple Silicon ou Intel, macOS 13 ou mais novo
- Xcode 15 ou mais novo (grátis na App Store; exige macOS 13.5 ou mais novo) — só para compilar; depois o app roda sozinho

## Como gerar o app (recomendado)

1. Descompacte o projeto; vai surgir a pasta **EstudaPDF**
2. Abra o **Terminal** (`⌘ + Espaço`, digite `Terminal`, Enter), digite `cd ` (com
   espaço), arraste a pasta EstudaPDF para dentro da janela do Terminal e aperte Enter
3. Rode:

```sh
chmod +x criar-app.sh
./criar-app.sh
```

4. Isso cria o **EstudaPDF.app** na pasta do projeto. Arraste ele para a pasta
   **Aplicativos** e abra normalmente. Não precisa de conta de desenvolvedor.

Para gerar e já instalar na pasta Aplicativos do seu usuário (`~/Applications`,
que o Finder mostra como "Aplicativos"):

```sh
./criar-app.sh instalar
```

## Como rodar pelo Xcode (para mexer no código)

1. Abra o arquivo `Package.swift` com o Xcode
2. No topo, selecione o esquema **EstudaPDF** e o destino **My Mac**
3. Aperte **⌘R**

## Primeiro uso

1. Clique em **Adicionar PDFs** (ou ⌘O) e selecione os PDFs dos cursos —
   pode selecionar vários de uma vez
2. Clique num curso para abrir. Ao fechar e reabrir, ele volta para a página onde você parou
3. Nos ajustes (engrenagem no canto inferior esquerdo), defina sua meta diária
   e os tempos do Pomodoro

## Atalhos

| Atalho | Ação |
|---|---|
| ⌘O | Adicionar PDFs |
| ⌘D | Marcar/desmarcar página como estudada |
| ⌘B | Adicionar marcador na página |
| ⌘S | Salvar nota da página (com a aba Notas aberta; a nota também salva sozinha ao digitar) |
| ⌘= / ⌘− | Zoom |

## Onde ficam seus dados

Progresso, marcadores, notas, metas e histórico de estudo ficam em:

```
~/Library/Application Support/EstudaPDF/library.json
```

Os PDFs **não** são copiados nem alterados: o app guarda uma referência para o
arquivo original. Se você mover ou renomear um PDF, o app tenta acompanhar;
se não encontrar, ele pede para você localizar o arquivo de novo — sem perder
o progresso. Remover um livro da biblioteca também **não apaga** o PDF do disco.

## Problemas comuns

- **`swift: command not found`** — instale o Xcode pela App Store e abra ele uma vez.
- **O macOS bloqueou a abertura do app** — clique com o botão direito no
  EstudaPDF.app → **Abrir** → **Abrir**. Só precisa fazer isso na primeira vez.
- **Erro ao compilar** — copie a mensagem de erro e me mande, que eu corrijo.
- **O macOS pediu permissão para acessar Documentos/Downloads** — permita: é o
  app reabrindo seus PDFs onde eles estão. Se você negar, o livro aparece como
  arquivo não encontrado.

## Estrutura do projeto

```
Package.swift                  manifesto do pacote Swift
criar-app.sh                   compila e monta o EstudaPDF.app
.github/workflows/             build opcional no GitHub Actions (Mac na nuvem)
icon.png                       ícone do app
Sources/EstudaPDF/
  EstudaPDFApp.swift           entrada do app
  ContentView.swift            janela principal (barra lateral + conteúdo)
  LibraryView.swift            biblioteca, capas e painel do dia
  ReaderView.swift             leitor, busca, marcadores, notas e progresso
  PDFKitView.swift             ponte SwiftUI ↔ PDFKit
  Pomodoro.swift               timer Pomodoro
  SettingsView.swift           metas e tempos do Pomodoro
  Models.swift                 modelos de dados
  LibraryStore.swift           persistência e regras de progresso
```

## Próxima versão (v2)

Flashcards a partir do texto selecionado, com revisão espaçada, e um modo de
revisão misturando exercícios dos capítulos já estudados.
