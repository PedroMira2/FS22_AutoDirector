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

## Instalação
1. Baixe `FS22_AutoDirector.zip` na aba **Releases** deste repositório (ou gere via `./tools/build_mod.sh`).
2. Copie o arquivo `.zip` para a pasta `mods` do FS22:
   - **Windows:** `Documentos\My Games\FarmingSimulator2022\mods\`
   - **Servidor dedicado:** envie o mesmo `.zip` para o painel de mods do servidor.
3. Ative o mod no save e pressione `Alt Esquerdo + D` no jogo.

## Validação e Empacotamento Local
```bash
./tools/build_mod.sh
```
Executa validação XML (`xmllint`), checagem estática Lua + servidor dedicado, verificação de `guiProfiles.xml`, callbacks/controles da GUI, simetria l10n (PT-BR/EN) e simetria dos streams de rede antes de gerar `build/FS22_AutoDirector.zip`.
