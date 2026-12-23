# FS22_AutoDirector (Diretor Autônomo da Fazenda)

Mod **multiplayer-first** para **Farming Simulator 22** (`descVersion="80"`, v`1.2.0.0`) que transforma funcionários da fazenda em gerentes autônomos de ciclo completo enquanto você passeia pelo mapa.

## Principais Recursos
- **Ciclo completo por objetivo:** Preparo do solo (pulado automaticamente se houver plantadeira direta) → Sementes (silo primeiro, compra só o que falta) → Plantio com reabastecimento contínuo (<15%) → 1ª e 2ª fertilização (sólido ou líquido, +100% colheita) → Controle de ervas daninhas (capinadeira ou herbicida) → Monitoramento de crescimento → Colheita com descarga automática do tanque (>=85%) → Transporte real (`AIJobDeliver` com fallback seguro no modo Híbrido) → Silo ou venda pelo melhor preço.
- **Calendário sazonal (`WAITING_SEASON`):** respeita `growthSystem:canFruitBePlanted` e aguarda automaticamente a janela correta de plantio.
- **Manutenção automática:** monitora combustível (`DIESEL`, `DEF`, `ELECTRICCHARGE`, `METHANE`) e desgaste (`>= 65%`) nos veículos ativos.
- **Pecuária e Estufas autônomas:** mantém currais alimentados/abastecidos com água e estufas supridas com água.
- **100% Multiplayer & Servidor Dedicado:** autoridade no servidor, isolamento estrito por `farmId`, feedback de rede e salvamento persistente em `autoDirector.xml`.
- **Painel 4 abas + HUD ao vivo:**
  - `Alt Esquerdo + D` — Abrir o painel **Diretor Autônomo** (Nova Ordem, Ordens Ativas, Frota & Finanças, Configurações)
  - `Alt Esquerdo + H` — Mostrar / Ocultar o HUD de funcionários ativos na tela

---

## Como Instalar (Passo a Passo)

> **IMPORTANTE:** **NÃO descompacte / NÃO extraia** o arquivo `FS22_AutoDirector.zip`. Ele deve ser colocado exatamente como `.zip` dentro da pasta `mods` do jogo.

### 1. Baixar o Mod
1. Vá até a aba **[Releases](../../releases/latest)** deste repositório.
2. Em **Assets**, baixe o arquivo **`FS22_AutoDirector.zip`**.

---

### 2. Steam (Windows)
1. Feche o Farming Simulator 22 se estiver aberto.
2. Abra o **Explorador de Arquivos** (`Win + E`).
3. Acesse a pasta:
   ```text
   C:\Users\SEU_USUARIO\Documents\My Games\FarmingSimulator2022\mods\
   ```
   *(Se a pasta `mods` não existir, crie uma pasta com o nome exato `mods`.)*
   *(Obs.: se você usa **OneDrive**, o caminho pode estar em `C:\Users\SEU_USUARIO\OneDrive\Documentos\My Games\FarmingSimulator2022\mods\`.)*
4. Copie o arquivo **`FS22_AutoDirector.zip`** para dentro dessa pasta.
5. Abra o jogo pela **Steam**.

---

### 3. Epic Games Store (Windows)
1. Feche o Farming Simulator 22 se estiver aberto.
2. Abra o **Explorador de Arquivos** (`Win + E`).
3. No menu lateral esquerdo, clique em **Documentos** (não precisa entrar em `C:\Users\...`).
4. Abra a pasta **`My Games`** → **`FarmingSimulator2022`** → **`mods`**.
   ```text
   Documentos\My Games\FarmingSimulator2022\mods\
   ```
   *(Se a pasta `mods` não existir dentro de `FarmingSimulator2022`, crie uma pasta com o nome exato `mods`. Em Windows em inglês a pasta `Documentos` aparece como `Documents`.)*
5. Copie **`FS22_AutoDirector.zip`** para dentro de `mods`.
6. Abra o jogo pela **Epic Games Store**.

---

### 4. GIANTS Software / Site Oficial / CD (Windows)
1. Feche o Farming Simulator 22.
2. Abra o **Explorador de Arquivos** e vá até:
   ```text
   C:\Users\SEU_USUARIO\Documents\My Games\FarmingSimulator2022\mods\
   ```
   *(Crie a pasta `mods` se ainda não existir.)*
3. Copie **`FS22_AutoDirector.zip`** para dentro dela.
4. Inicie o jogo normalmente.

---

### 5. Xbox App / Microsoft Store (PC)
1. Feche o jogo.
2. Abra o **Explorador de Arquivos** e vá até:
   ```text
   C:\Users\SEU_USUARIO\Documents\My Games\FarmingSimulator2022\mods\
   ```
   *(O FS22 no PC via Xbox App usa a mesma pasta `Documents\My Games\FarmingSimulator2022\mods\`.)*
3. Copie **`FS22_AutoDirector.zip`** para dentro dela.
4. Abra o jogo pelo **Xbox App**.

---

### 6. macOS (Steam / App Store)
1. Feche o Farming Simulator 22.
2. Abra o **Finder**, pressione **`Cmd + Shift + G`** e cole:
   ```text
   ~/Library/Application Support/FarmingSimulator2022/mods/
   ```
   *(Se a pasta `mods` não existir, crie-a.)*
3. Copie **`FS22_AutoDirector.zip`** para dentro dessa pasta.
4. Abra o jogo.

---

### 7. Linux / Steam Deck (Proton)
1. Feche o jogo.
2. No Steam (ou modo Desktop do Steam Deck), o prefixo Proton padrão do FS22 (AppID `1248130`) fica em:
   ```text
   ~/.local/share/Steam/steamapps/compatdata/1248130/pfx/drive_c/users/steamuser/Documents/My Games/FarmingSimulator2022/mods/
   ```
   *(Se sua biblioteca Steam estiver em outro disco ou cartão SD, substitua `~/.local/share/Steam` pelo caminho da sua biblioteca.)*
3. Copie **`FS22_AutoDirector.zip`** para dentro dessa pasta.
4. Inicie o jogo normalmente.

---

### 8. Servidor Dedicado Multiplayer (Nitrado, G-Portal, 4Netplayers, VPS, etc.)
1. **No servidor:**
   - Pare/pause o servidor antes de enviar o mod.
   - Abra o painel web do servidor → seção **Mods** → clique em **Upload / Enviar Mod**.
   - Envie o arquivo **`FS22_AutoDirector.zip`**.
   - Ative/marque **`FS22_AutoDirector`** na lista de mods ativos do servidor.
   - Inicie o servidor novamente.
2. **Nos PCs dos jogadores:**
   - Todos os jogadores que vão entrar devem ter o **mesmo** arquivo `FS22_AutoDirector.zip` instalado na própria pasta `mods` (seguindo os passos acima conforme a plataforma de cada um).
   - *Dica:* mantenha exatamente o mesmo nome de arquivo `FS22_AutoDirector.zip` para evitar erro de mod ausente/diferente no multiplayer.

---

### 9. Como Ativar no Jogo (Todas as Plataformas)
1. No menu principal do FS22, clique em **Carreira** (ou **Multiplayer**).
2. Escolha seu save (ou crie um novo) e clique em **Iniciar / Continuar**.
3. Na tela **Seleção de Mods / DLCs**, procure por **Diretor Autônomo - Funcionários da Fazenda** (`FS22_AutoDirector`).
4. **Marque a caixinha** para ativar e clique em **Iniciar**.
5. Dentro do mapa, pressione:
   - **`Alt Esquerdo + D`** → Abre o painel **Diretor Autônomo**.
   - **`Alt Esquerdo + H`** → Mostra ou oculta o HUD de funcionários ativos.

---

## Como Atualizar para uma Nova Versão
1. Feche o jogo (ou pare o servidor).
2. Baixe o novo `FS22_AutoDirector.zip` da aba **Releases**.
3. Substitua o arquivo antigo dentro da pasta `mods` (mantendo apenas **uma** cópia do mod).
4. Suas ordens e configurações salvas em `autoDirector.xml` no savegame serão preservadas automaticamente.

---

## Problemas Comuns
- **O mod não aparece na lista do jogo:**
  - Confirme que você **não extraiu** o `.zip` e que não ficou com nome duplicado como `FS22_AutoDirector (1).zip`.
  - Confirme que o arquivo está exatamente dentro da pasta `mods` (e não em uma subpasta dentro dela).
- **A tecla `Alt Esquerdo + D` não abre o painel:**
  - Verifique se outro mod está usando o mesmo atalho em **Configurações → Controles** e altere o atalho de *Diretor Autônomo: Abrir painel*.
- **Verificar erros:**
  - Abra o arquivo `log.txt` na pasta `FarmingSimulator2022` (um nível acima de `mods`) e procure por `[FS22_AutoDirector]`.

---

## Validação e Empacotamento Local
```bash
./tools/build_mod.sh
```
Executa validação XML (`xmllint`), checagem estática Lua + servidor dedicado, verificação de `guiProfiles.xml`, callbacks/controles da GUI, simetria l10n (PT-BR/EN) e simetria dos streams de rede antes de gerar `build/FS22_AutoDirector.zip`.
