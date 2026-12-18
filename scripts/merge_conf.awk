# Junta o odoo.conf gerado a partir do .env com as alterações do utilizador
# em config/odoo.local.conf (corre no host, chamado pelo `make conf`):
#
#   awk -f scripts/merge_conf.awk config/odoo.local.conf odoo.conf.gerado
#
# - Cada opção definida em odoo.local.conf substitui a do .env com o mesmo
#   nome (fica comentada no sítio original, para se ver que foi substituída).
# - Opções que só existem em odoo.local.conf são acrescentadas no fim.
# - Só a secção [options] conta (é a única que o Odoo lê do ficheiro); linhas
#   fora dela, comentários e linhas em branco de odoo.local.conf são ignorados.
#
# O Odoo não aceita a mesma opção duas vezes no ficheiro (o configparser
# rejeita duplicados), por isso a junção é feita aqui e não por concatenação.

function key_of(line,    k) {
    k = line
    sub(/^[[:space:]]*/, "", k)
    sub(/[[:space:]]*[=:].*$/, "", k)
    return k
}

# 1.º ficheiro: odoo.local.conf (pode estar vazio ou não existir — /dev/null).
# Compara pelo nome e não com FNR == NR, que falha quando o 1.º está vazio.
FILENAME == ARGV[1] {
    if ($0 ~ /^[[:space:]]*\[/) {
        section = $0
        gsub(/[][[:space:]]/, "", section)
        next
    }
    if (section != "" && section != "options") next
    if ($0 ~ /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[=:]/) {
        k = key_of($0)
        if (!(k in local)) order[++n] = k
        local[k] = $0
    }
    next
}

# 2.º ficheiro: o odoo.conf gerado a partir do .env
{
    if ($0 ~ /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[=:]/) {
        k = key_of($0)
        if (k in local) {
            print "# " $0 "    ← substituído em config/odoo.local.conf"
            next
        }
    }
    print
}

END {
    if (n > 0) {
        print ""
        print "# --- config/odoo.local.conf (estas opções têm prioridade sobre o .env)"
        for (i = 1; i <= n; i++) print local[order[i]]
    }
}
