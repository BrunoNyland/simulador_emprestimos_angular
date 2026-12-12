#!/usr/bin/env bash
# gerado: modelo=angular-estatico hash=db95e8090a6203a4
# =============================================================================
# Deploy Angular estático — modelo das ferramentas-vps (deploy/angular-estatico.sh)
# =============================================================================
# GERADO por gerar-deploy. NÃO EDITE AQUI: o gerador recusa sobrescrever um
# deploy.sh editado à mão, e a correção se perderia. O que é do site fica em
# deploy.conf (variáveis e, se preciso, funções etapa_* que substituem as do
# modelo); o que vale para todos, no modelo, em /projects/ferramentas-vps.
#
# O repositório (em /projects) não é servido: o nginx serve DESTINO. Por isso
# o merge vem antes dos testes: nada muda no ar até o build passar.
#
# Ordem padrão: fetch -> merge --ff-only -> npm ci -> lint e testes (pulados
# se a mesma árvore já passou) -> build numa pasta temporária -> precomprimir
# -> publica (index.html por último) -> confere pelo nginx.
#
# Os arquivos de builds anteriores ficam DIAS_MANTER no DESTINO: uma aba
# aberta durante o deploy não pede um chunk que já não existe.
#
# Uso: ./deploy.sh
# =============================================================================
# Corpo num bloco: o git merge pode reescrever este arquivo durante a execução.
# shellcheck disable=SC2329  # etapa_* e ao_sair são chamadas por nome
{
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cd "${ROOT}"

log() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# ── Padrões (o deploy.conf sobrescreve) ──────────────────────────────────────
NOME=""                  # curto: trava e marca da árvore testada
DOMINIO=""               # sem https://
DESTINO=""               # vazio: /var/www/DOMINIO
BRANCH="main"
DIAS_MANTER=7            # arquivos fora do build novo saem depois disso
PRESERVAR=('.well-known')   # nomes no topo do DESTINO que o deploy nunca apaga
SMOKE_URLS=("/ 200")     # "caminho código", pelo nginx; o main-*.js entra sozinho
JS_BROTLI=1              # 1: o main-*.js tem de vir com content-encoding: br
HEADERS_SEG=('strict-transport-security:' 'x-content-type-options:.*nosniff' \
    'x-frame-options:' 'referrer-policy:' 'permissions-policy:')
ETAPAS=(merge deps testes build comprimir publicar smoke)

[[ -f "${ROOT}/deploy.conf" ]] || die "Falta ${ROOT}/deploy.conf."
# shellcheck source=/dev/null
source "${ROOT}/deploy.conf"
[[ -n "${NOME}" && -n "${DOMINIO}" ]] || die "deploy.conf precisa de NOME e DOMINIO."
DESTINO="${DESTINO:-/var/www/${DOMINIO}}"
TESTADAS="/var/lib/deploy-testado/${NOME}"

exec 9>"/run/lock/${NOME}-deploy.lock"
flock -n 9 || die "Outro deploy de ${NOME} está rodando."

SAIDA="$(mktemp -d "${TMPDIR:-/tmp}/${NOME}-build.XXXXXX")"
NOVO="${SAIDA}/browser"
ao_sair() {
    local rc=$?
    rm -rf -- "${SAIDA:?}"
    ((rc == 0)) || printf '\n\033[1;31m✗ Deploy falhou (código %s); o site no ar não mudou se a falha veio antes de "publicar".\033[0m\n' "${rc}" >&2
}
trap ao_sair EXIT

# ── Etapas padrão ────────────────────────────────────────────────────────────
etapa_merge() {
    log "merge --ff-only de origin/${BRANCH}"
    git merge --ff-only --quiet "origin/${BRANCH}"
    echo "Versão: $(git log -1 --format='%h %s')"
}

etapa_deps() {
    log "npm ci"
    npm ci --no-audit --no-fund --loglevel=error
}

# Conferências do site; o deploy.conf troca por etapa_conferir se o projeto
# tiver um script próprio (npm run check).
etapa_conferir() {
    npm run -s format:check
    npm run -s lint
    npx ng test --watch=false
}

etapa_testes() {
    local arvore
    arvore=$(git rev-parse "HEAD^{tree}")
    if grep -qs "^${arvore} " "${TESTADAS}"; then
        log "Árvore ${arvore:0:12} já testada em $(grep -s "^${arvore} " "${TESTADAS}" | tail -1 | cut -d' ' -f2-): lint e testes pulados"
        return 0
    fi
    log "Formatação, lint e testes"
    etapa_conferir
    install -d /var/lib/deploy-testado
    { { grep -sv "^${arvore} " "${TESTADAS}" || true; } | tail -n 29
      echo "${arvore} $(date '+%d/%m/%Y %H:%M') $(git rev-parse --short=12 HEAD)"; } > "${TESTADAS}.novo"
    mv "${TESTADAS}.novo" "${TESTADAS}"
}

etapa_build() {
    log "Build"
    npx ng build --output-path "${SAIDA}"
}

etapa_comprimir() {
    [[ -f "${NOVO}/index.html" ]] || die "Build sem ${NOVO}/index.html."
    log "Compactando (brotli -q 11, gzip -9)"
    precomprimir "${NOVO}"
    du -sh --apparent-size "${NOVO}" | cut -f1 | xargs echo "Tamanho com as versões compactadas:"
}

etapa_publicar() {
    log "Publicando em ${DESTINO}"
    install -d "${DESTINO}"
    # Tudo menos o index.html primeiro: quando o index novo entra, os arquivos
    # que ele referencia já estão lá.
    rsync -a --exclude='/index.html*' "${NOVO}/" "${DESTINO}/"
    rsync -a "${NOVO}"/index.html* "${DESTINO}/"
    # Remove o que não é deste build e tem mais de DIAS_MANTER dias.
    local p filtro=()
    for p in "${PRESERVAR[@]}"; do filtro+=(-e "^\./${p}\(/\|$\)"); done
    ( cd "${NOVO}" && find . -type f | sort ) > "${SAIDA}/atuais.txt"
    ( cd "${DESTINO}" && find . -type f -mtime +"${DIAS_MANTER}" | sort ) \
        | { if ((${#filtro[@]})); then grep -v "${filtro[@]}" || true; else cat; fi; } \
        | comm -23 - "${SAIDA}/atuais.txt" \
        | while IFS= read -r f; do rm -f -- "${DESTINO:?}/${f#./}"; done
    find "${DESTINO}" -mindepth 1 -type d -empty -delete
    chown -R www-data:www-data "${DESTINO}"
}

etapa_smoke() {
    log "Conferindo https://${DOMINIO}"
    local js item caminho esperado codigo cab h
    js="$(grep -o 'main-[A-Za-z0-9_-]*\.js' "${NOVO}/index.html" | head -1 || true)"
    [[ -n "${js}" ]] || die "index.html sem main-*.js."
    for item in "${SMOKE_URLS[@]}" "/${js} 200"; do
        caminho="${item% *}"; esperado="${item##* }"
        codigo="$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept-Encoding: br' "https://${DOMINIO}${caminho}")"
        printf '  %s %s\n' "${codigo}" "${caminho}"
        [[ "${codigo}" == "${esperado}" ]] || die "${caminho}: esperado ${esperado}, veio ${codigo}."
    done
    if ((JS_BROTLI)); then
        curl -sI -H 'Accept-Encoding: br' "https://${DOMINIO}/${js}" | tr -d '\r' \
            | grep -qi '^content-encoding: br' || die "/${js} sem content-encoding: br."
        echo "  ${js} em brotli"
    fi
    cab="$(curl -sI "https://${DOMINIO}/" | tr -d '\r')"
    for h in "${HEADERS_SEG[@]}"; do
        grep -qi "^${h}" <<<"${cab}" || die "Header de segurança ausente: ${h%%:*}"
    done
    echo "  headers de segurança ok"
}

# ── Execução ─────────────────────────────────────────────────────────────────
# Segunda leitura: as etapa_* do deploy.conf substituem as padrão acima.
# shellcheck source=/dev/null
source "${ROOT}/deploy.conf"

log "fetch origin/${BRANCH}"
[[ "$(git branch --show-current)" == "${BRANCH}" ]] || die "O clone não está em ${BRANCH}."
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || die "Há alterações não commitadas em ${ROOT}: commit e push antes do deploy."
git fetch --quiet origin "${BRANCH}"

for e in "${ETAPAS[@]}"; do
    declare -F "etapa_${e}" >/dev/null || die "Etapa desconhecida: ${e}"
    "etapa_${e}"
done

printf '\n\033[1;32m✅ Deploy concluído (%s) em https://%s\033[0m\n' "$(git rev-parse --short HEAD)" "${DOMINIO}"
exit
}
