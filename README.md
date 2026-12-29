# EstudaPDF

App nativo de macOS (SwiftUI + PDFKit) para estudar os PDFs e arquivos Markdown dos cursos no MacBook.
O problema que ele resolve não é abrir PDF — é **estudar**: continuar de onde parou,
registrar o avanço e manter constância.

## O que tem no app (versão 2.5)

- **Biblioteca** com os cursos, capa (primeira página do PDF; selo MD no Markdown), total de páginas/seções e % estudado
- **Percepção de velocidade** (novidade da v2.5): abrir livro troca de tela na hora e mostra o esqueleto da página enquanto o documento abre; importar mostra a etapa, o arquivo N de M, quantos faltam e a barra real, com cartões esqueleto na biblioteca; buscar no PDF mostra quantos resultados já achou; marcar página, marcador, nota e cartão refletem na tela no clique (a gravação em disco roda em segundo plano); ir para página/seção, meta diária e renomear aceitam formato tolerante ("p. 12", "20 páginas") e avisam na hora se o valor foi limitado; a ordenação da biblioteca e a aba do painel ficam como você deixou
- **Fórmulas LaTeX no Markdown** (desde a v2.4): `$...$` no meio do texto e `$$...$$` em bloco (o formato que o MinerU gera ao converter PDF para Markdown) são desenhados como fórmula de verdade — fração empilhada, raiz, somatório e integral com limites, gregas, matrizes (`pmatrix`, `cases`, `aligned`), `\left( \right)`, `\text{...}` e sub/sobrescritos aninhados. Tudo offline, sem dependência externa: nenhum comando LaTeX é executado, e fórmula fora do subconjunto suportado aparece como o texto original, legível. A busca encontra o texto da fórmula, e selecionar/copiar um trecho com fórmula leva o LaTeX original (bom para flashcard). Preço em reais ("R$ 10") não vira fórmula
- **Markdown (.md/.markdown)** (desde a v2.3): importar junto dos PDFs, leitura formatada (títulos, listas, código, tabelas, citações, imagens locais), busca, marcadores, notas e flashcard da seleção. O progresso é por **seções** (títulos do documento) em vez de páginas, e a meta diária conta seções nos arquivos Markdown. Editou o arquivo fora do app? Ele relê ao voltar para a janela (ou pelo botão de recarregar) sem apagar progresso, notas nem marcadores. Imagem remota **não é baixada** (aparece um aviso no lugar) e HTML embutido é mostrado como texto, nunca executado
- **Leitor que reabre exatamente na página onde você parou**
- **Marcar página como estudada** (ou "marcar até aqui") e **registrar exercícios feitos**
- **Marcadores e anotações por página**
- **Busca de texto** dentro do PDF aberto, com navegação entre resultados
  (busca assíncrona, sem travar a tela; mostra no máximo 500 resultados, com "+" quando há mais)
- **Meta diária** de páginas e minutos, **sequência de dias estudados** e **Pomodoro** embutido, com sino ao fim de cada fase: duas badaladas graves ao fim do foco e três agudas ao fim da pausa (pular manualmente não toca)
  (uma página só conta na meta depois de uns 8 segundos nela — folhear rápido não conta)
- Índice interno do PDF (quando o arquivo tem), zoom e ir para uma página específica
- **Flashcards com revisão espaçada** (novidade da v2): crie cartões a partir do
  texto selecionado no PDF ou manualmente, e revise os que vencem a cada dia.
  As revisões contam como atividade do dia e mantêm sua sequência

- **Visual novo na v2.1**: laranja como cor de destaque, cartões de estatísticas
  do dia, grade de livros em cartões horizontais com capa e botão de continuar,
  busca e ordenação na biblioteca e Pomodoro em cartão na barra lateral

Tudo funciona offline. Nenhum dado sai do seu Mac.

### Regras de percepção de velocidade (v2.5)

Entraram as que cabem de verdade num app local de estudo: **Postel** (entrada
tolerante em página/seção, metas, renomear e flashcard), **ilusão do trabalho**
(etapa escrita na importação, abertura e busca, em vez de rodinha), **validação
na hora** (aviso enquanto digita, sem esperar salvar), **mostrar aos poucos**
(grade preguiçosa e capas em segundo plano), **tela esqueleto** (página, índice
e cartões de importação na forma do conteúdo), **interface otimista** (clique
reflete na tela e a gravação vai para segundo plano), **0,1 segundo** (abrir
PDF, buscar no Markdown e resolver capas fora da thread principal; zoom do
Markdown coalesce cliques rápidos) e **espera com prazo** (arquivo N de M,
quantos faltam e percentual real). O **efeito do padrão** já existia onde faz
sentido (atividade ligada a 120 s, Pomodoro 25/5, verso do cartão pré-preenchido
a partir da seleção); nesta versão a ordenação da biblioteca e a aba do painel
passaram a lembrar a última escolha. Não entrou prazo em segundos/ETA: o app
não sabe quanto um PDF grande demora para abrir, então mostra contagem e
fração reais em vez de inventar um tempo.

## Requisitos

- Mac com macOS 13 ou mais novo. O app pronto para baixar é para **Apple Silicon** (M1 em diante); em Mac Intel, compile você mesmo (abaixo)
- Xcode 15 ou mais novo (grátis na App Store; exige macOS 13.5 ou mais novo) — só para compilar você mesmo; baixando o app pronto (abaixo), não precisa

## Baixar o app pronto (recomendado, sem compilar)

O app já vem compilado pelo GitHub Actions a cada atualização:

1. Abra o repositório **https://github.com/smacena/estuda-pdf** e clique na aba **Actions**
   (para baixar, você precisa estar **logado no GitHub** — o GitHub só entrega
   o arquivo para quem está logado)
2. Clique na execução mais recente com o ✓ verde (**Build EstudaPDF (macOS)**)
3. No fim da página, em **Artifacts**, baixe o **EstudaPDF-macOS.zip**
4. Descompacte o arquivo baixado: dele sai o **EstudaPDF.app**
5. Arraste o **EstudaPDF.app** para a pasta **Aplicativos**
6. Na primeira abertura, o macOS bloqueia por ser um app não notarizado.
   No **macOS 15 ou mais novo**: tente abrir o app (vai bloquear), clique em
   **Concluído**, depois vá em **Ajustes do Sistema → Privacidade e Segurança**,
   role até o aviso sobre o EstudaPDF e clique em **Abrir Mesmo Assim**.
   No macOS 14 ou anterior: clique com o **botão direito** no EstudaPDF.app →
   **Abrir** → **Abrir**. Isso se repete a cada nova versão baixada;
   compilando você mesmo, não acontece

> O arquivo para baixar (artifact) fica disponível por 90 dias após cada
> compilação. Se ele tiver expirado, basta compilar você mesmo ou pedir uma
> nova compilação na aba Actions.

## Compilar você mesmo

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

1. Clique em **Adicionar PDF/MD** (ou ⌘O) e selecione os PDFs e arquivos Markdown dos cursos —
   pode selecionar vários de uma vez
2. Clique num curso para abrir. Ao fechar e reabrir, ele volta para a página (ou seção, no Markdown) onde você parou
3. Nos ajustes (engrenagem no canto inferior esquerdo), defina sua meta diária
   e os tempos do Pomodoro. Lá também fica **"Exigir atividade para contar
   minutos"** (ligada por padrão): minutos de leitura e do Pomodoro só contam
   com uso recente de teclado ou mouse — o limiar padrão é 120 segundos sem
   atividade (dá para mudar para 1 ou 5 minutos). Desligando, os minutos
   contam com o app aberto, como antes

## Flashcards e revisão espaçada

- **Criar a partir do livro:** no leitor (PDF ou Markdown), selecione um trecho do texto e clique em
  **Criar flashcard**. O verso já vem preenchido com o trecho, o livro e a página/seção;
  você escreve a pergunta na frente e salva. (PDF escaneado, sem texto
  selecionável, não funciona assim — crie o cartão manualmente.)
- **Criar manualmente:** na barra lateral, **Flashcards** → **Novo cartão**.
- **Revisar:** o número ao lado de **Flashcards** na barra lateral é quantos
  cartões vencem hoje. Clique em **Começar revisão**, tente lembrar a resposta,
  clique em **Mostrar resposta** e dê uma nota. Cada botão mostra quando o
  cartão volta:
  - **De novo** — não lembrou: o cartão repete ainda nesta sessão
    (o botão mostra "agora")
  - **Difícil** — lembrou com esforço: volta em pouco tempo
  - **Bom** — lembrou bem: 1 dia, depois 3 dias, depois intervalos cada vez maiores
  - **Fácil** — lembrou na hora: intervalo bem maior
- Na mesma tela fica a lista de todos os cartões, com busca, filtro por livro,
  edição e exclusão.

## Atalhos

| Atalho | Ação |
|---|---|
| ⌘O | Adicionar PDF/MD |
| ⌘D | Marcar/desmarcar página/seção como estudada |
| ⌘B | Adicionar marcador na página/seção |
| ⌘S | Salvar nota da página/seção (com a aba Notas aberta; a nota também salva sozinha ao digitar) |
| ⌘= / ⌘− | Zoom |
| Espaço ou Return | Mostrar resposta do flashcard |
| 1 / 2 / 3 / 4 | Nota do flashcard (De novo / Difícil / Bom / Fácil) |
| ⌘Z | Desfazer a última nota de flashcard |

Também dá para arrastar PDFs e arquivos Markdown para a janela do app, ou
clicar com o botão direito num deles no Finder → **Abrir com** →
**EstudaPDF**: o livro é importado (sem duplicar se já existir) e aberto.

## Onde ficam seus dados

Progresso, marcadores, notas, flashcards, metas e histórico de estudo ficam em:

```
~/Library/Application Support/EstudaPDF/library.json
```

Os arquivos **não** são copiados nem alterados: o app guarda uma referência
para o arquivo original. Se você mover ou renomear um PDF ou Markdown, o app
tenta acompanhar; se não encontrar, ele pede para você localizar o arquivo de
novo — sem perder o progresso. Remover um livro da biblioteca também **não
apaga** o arquivo do disco.

## Recuperar dados

Na mesma pasta do `library.json` ficam as cópias de segurança:

- `library.json.bak` — o estado anterior à última gravação
- `library-AAAA-MM-DD.json` — snapshot diário (os 14 dias mais recentes)
- `library.json.corrompido` — cópia preservada quando o arquivo principal
  estava ilegível ou parte dele precisou ser descartada (o app avisa na tela)

Para restaurar: feche o app, renomeie a cópia desejada para `library.json`
(substituindo o atual) e abra o app de novo.

## Problemas comuns

- **`swift: command not found`** — instale o Xcode pela App Store e abra ele uma vez.
- **O macOS bloqueou a abertura do app** — no macOS 15+: tente abrir,
  clique em **Concluído** e depois em **Ajustes do Sistema → Privacidade e
  Segurança → Abrir Mesmo Assim**. No macOS 14 ou anterior: botão direito no
  EstudaPDF.app → **Abrir** → **Abrir**. Repete a cada versão baixada.
- **Erro ao compilar** — rode `swift build` no Terminal dentro da pasta do projeto e verifique a primeira mensagem de erro; ela aponta o arquivo e a linha do problema.
- **O macOS pediu permissão para acessar Documentos/Downloads** — permita: é o
  app reabrindo seus arquivos onde eles estão. Se você negar, o livro aparece como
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
  ReaderView.swift             leitor de PDF, busca, marcadores, notas e progresso
  MarkdownReaderView.swift     leitor de Markdown (seções no lugar de páginas)
  Markdown.swift               parser de Markdown e políticas de link/imagem — testável
  LaTeX.swift                  parser do subconjunto de LaTeX das fórmulas — testável
  MathRendering.swift          desenho das fórmulas (fração, raiz, matriz…) no leitor
  PDFKitView.swift             ponte SwiftUI ↔ PDFKit
  Pomodoro.swift               timer Pomodoro
  ActivityTracking.swift       ociosidade de teclado/mouse (contagem de minutos)
  SettingsView.swift           metas, Pomodoro e contagem de minutos
  Models.swift                 modelos de dados (livros, flashcards, atividade)
  LibraryStore.swift           persistência e regras de progresso
  StudyLogic.swift             regras puras (streak, metas, clamps) — testáveis
  SpacedRepetition.swift       agendador de revisão espaçada — testável
  FlashcardsView.swift         sessão de revisão e lista de cartões
  Theme.swift                  identidade visual (laranja, cartões, barras)
Testes/
  main.swift                   suíte de testes de lógica (520 verificações)
  run-tests.sh                 roda parse + testes + checagens do script
```

## Testes

A lógica pura (persistência tolerante, streak, metas, agendador de revisão)
tem uma suíte executável que roda sem abrir o app — no Mac ou em Linux com a
toolchain Swift instalada:

```sh
./Testes/run-tests.sh
```

Ela confere a sintaxe de todos os arquivos Swift, faz typecheck da lógica
pura com warnings como erros, compila e executa os testes de lógica
(**520 verificações**, em `-Onone` e em `-O`) e valida os scripts
(`bash -n`, shellcheck se houver, argumentos inválidos do `criar-app.sh`).
A cobertura inclui: sequências longas e invariantes do agendador de revisão
espaçada, decode tolerante com JSON truncado/tipos errados/números extremos,
streak e poda de atividade nas bordas (virada de ano, ano bissexto, fusos
extremos), progresso e clamps, decisões do Pomodoro, normalização do texto
selecionado, busca/ordenação da biblioteca, parser de Markdown (seções,
listas, tabelas, links, imagens, políticas de segurança), parser de
fórmulas LaTeX (estrutura, casos do MinerU, inválidas, preço em reais,
comandos perigosos inertes, tetos contra fórmula patológica) e round-trip de uma biblioteca
grande sintética (50 livros, 500 flashcards, 365 dias de atividade).
O que ela **não** substitui é compilar o app inteiro no Xcode/macOS:
SwiftUI e PDFKit só existem no Mac — essa confirmação é o build no
GitHub Actions.
