# FS22_AutoDirector (Diretor Autônomo da Fazenda)

Suite completa **multiplayer-first** de automação e comando para **Farming Simulator 22** (`descVersion="80"`, **v1.6.1.0**).

## Novidades da v1.6.1.0 (Piloto `ADFieldPilot` v2: Reconhecimento Real de Campo, Direção Pure-Pursuit & Ativação Real de Implementos)
- **Ativação real de colheitadeiras, plantadeiras, cultivadores e pulverizadores:** o piloto dispara os eventos oficiais do FS22 (`onAIImplementStart`, `aiImplementStartLine`, `STATE_CHANGE_AI_START_LINE`), **aguarda os implementos terminarem de desdobrar (`Foldable:getIsUnfolded()`)** antes de ligar/abaixar, e revalida continuamente durante toda a fileira para garantir que estão realmente colhendo, plantando ou preparando o solo.
- **Reconhecimento real da geometria do campo:** lê **todos** os paralelogramos de `fieldDimensions`, alinha no eixo principal do campo e recorta cada fileira exatamente nas bordas reais via `FSDensityMapUtil.getIsFieldAtWorldPos` (funciona em campos retangulares, inclinados ou irregulares).
- **Direção Pure-Pursuit estável (sem rodar em círculos):** pontos densos a cada 4 m, curvas em U arredondadas de 4 pontos nas cabeceiras, avanço automático ao ultrapassar waypoint, e proteção contra inversão de curvatura em `AIVehicleUtil.driveToPoint`.

## Novidades da v1.3.0.0 (20+ Funções Integradas)

### Lavoura & Automação Avançada
- Ciclo completo autônomo: preparo do solo (pula se houver plantadeira direta), sementes (silo primeiro + compra só do déficit + reabastecimento contínuo <15%), 1ª e 2ª fertilização (+100%, sólido/líquido), **calcário automático**, controle de **ervas daninhas**, consciência do **calendário sazonal (`WAITING_SEASON`)**, descarga automática da colheitadeira (>=85%), entrega real por carreta (`AIJobDeliver` com fallback Híbrido) e venda no pico de preço.
- **Rotação automática de culturas** entre ciclos repetidos.
- **Aluguel automático de máquinas** (quando faltar implemento próprio).
- **Recolher/vender fardos** da fazenda.
- **Templates rápidos (1 clique)** para salvar e reaplicar combos de ordem.
- **Manutenção automática:** combustível (`DIESEL`, `DEF`, `ELECTRICCHARGE`, `METHANE`) e reparo de desgaste (>=65%).
- **Pecuária, Estufas e Fábricas:** mantém currais alimentados/com água, estufas supridas, **venda automática de saídas de fábricas** e **auto-expansão de campos**.

### Frota, Motorista & Qualidade de Vida
- **Motorista Particular (`Chauffeur`)** para levar seu veículo até Loja ou Silo.
- **Comboio (`Follow-Me`)** integrado e botão **Estacionar Garagem** para veículos ociosos.
- **Teleporte rápido (`Ir/Entrar`)** para qualquer máquina de uma ordem ativa.
- **Limite de velocidade da frota** (18 km/h Eco / 32 km/h / 50 km/h).
- **Ranking de lucro por funcionário** (lucro, hectares e ciclos concluídos).

### Finanças, Admin & Multiplayer
- **Adicionar / Remover Dinheiro** (`+10k`, `+100k`, `+1M`, `-10k`, `-100k`) — *trava de Admin/Host no multiplayer*.
- **Desbloquear todas as conquistas nativas** (`g_achievementManager:tryUnlock`) — *Admin/Host*.
- **Banco Inteligente:** empréstimo customizado (`+100k` / `-100k` / quitar tudo) com juros semanais.
- **Subsídio Co-op (%)** configurável para reduzir custos de insumos/salários/manutenção.
- **Controle de Horário e Clima** (`+1h`, `+6h`, pular noite, `1x/5x/30x/120x`, Sol/Chuva) — *Admin/Host*.
- **Log de Auditoria Multiplayer** e **Alertas prioritários no HUD** ao vivo.

**Atalhos:** `Alt Esquerdo + D` (painel 6 abas) | `Alt Esquerdo + H` (mostrar/ocultar HUD).

---

## Como Atualizar com 1 Clique (GitHub)
Baixe **`atualizar_mod.bat`** (Windows) ou **`atualizar_mod.sh`** (Linux / Steam Deck / macOS) da aba **Releases** e execute antes de abrir o jogo: ele busca automaticamente a última release aqui no GitHub e substitui `FS22_AutoDirector.zip` na sua pasta `mods`.
*(Obs.: se este repositório estiver **privado**, defina a variável de ambiente `GITHUB_TOKEN` ou torne o repositório público para que seus amigos atualizem sem login.)*

---

## Como Instalar Manualmente (Passo a Passo)

> **IMPORTANTE:** **NÃO extraia / NÃO descompacte** `FS22_AutoDirector.zip`.

### 1. Baixar
Role até **Assets** em **[Releases](../../releases/latest)** e baixe `FS22_AutoDirector.zip`.

### 2. Steam / GIANTS / Xbox App (Windows)
Copie `FS22_AutoDirector.zip` para:
```text
Documentos\My Games\FarmingSimulator2022\mods\
```
*(Se usar OneDrive, pode estar em `OneDrive\Documentos\My Games\FarmingSimulator2022\mods\`. Em Windows em inglês, `Documents`.)*

### 3. Epic Games Store (Windows)
1. Feche o Farming Simulator 22.
2. Abra o Explorador de Arquivos (`Win + E`).
3. No menu lateral esquerdo, clique em **Documentos** → **`My Games`** → **`FarmingSimulator2022`** → **`mods`**.
   ```text
   Documentos\My Games\FarmingSimulator2022\mods\
   ```
4. Copie `FS22_AutoDirector.zip` para dentro de `mods`.

### 4. macOS
```text
~/Library/Application Support/FarmingSimulator2022/mods/
```

### 5. Linux / Steam Deck (Proton)
```text
~/.local/share/Steam/steamapps/compatdata/1248130/pfx/drive_c/users/steamuser/Documents/My Games/FarmingSimulator2022/mods/
```

### 6. Servidor Dedicado Multiplayer
1. Pare o servidor e envie `FS22_AutoDirector.zip` na aba **Mods → Upload** do painel.
2. Ative `FS22_AutoDirector` e reinicie o servidor.
3. Todos os jogadores devem instalar o **mesmo** `FS22_AutoDirector.zip`.

### 7. Ativar no Jogo
No menu do FS22 (**Carreira** ou **Multiplayer**), marque **Diretor Autônomo - Funcionários da Fazenda** na tela de seleção de mods e entre no mapa. Pressione **`Alt Esquerdo + D`** para abrir o painel.

---

## Validação & Build Local
```bash
./tools/build_mod.sh
```
