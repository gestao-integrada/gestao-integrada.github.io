#!/usr/bin/python3
# Filtro CUPS do totem: PDF -> ESC/POS (impressora térmica de 80 mm, ICOD PT80KM / Custom / compatíveis).
# - Corta a sobra branca em volta do que o Chrome mandou (margens, folha maior que o papel)
#   e centraliza o conteúdo nos 72 mm úteis (576 pontos a 203 dpi). Nunca corta nada à direita.
# - Junta todas as páginas num papel só e corta uma vez no fim.
# Uso pelo CUPS: totem-escpos job user title copies options [arquivo]   (sem arquivo = lê do stdin)
# Teste manual:  python3 escpos80.py 1 u t 1 "" voucher.pdf > saida.bin
import os, re, subprocess, sys, tempfile

LARGURA = 576          # pontos úteis (72 mm a 203 dpi)
DPI_MAX = 203          # resolução real da cabeça térmica
LIMIAR = 150           # cinza < LIMIAR vira preto
FOLGA = 8              # pontos em branco mantidos em cima/embaixo de cada página


def log(nivel, msg):
    sys.stderr.write("%s: totem-escpos: %s\n" % (nivel, msg)); sys.stderr.flush()


def pgm(pdf, pagina, dpi, x=None, y=None, w=None, h=None):
    """Renderiza uma página em tons de cinza; devolve (largura, altura, bytes)."""
    cmd = ["pdftoppm", "-gray", "-r", "%.3f" % dpi, "-f", str(pagina), "-l", str(pagina), "-singlefile", "-aa", "yes"]
    if w:
        cmd += ["-x", str(x), "-y", str(y), "-W", str(w), "-H", str(h)]
    cmd += [pdf]
    out = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
    m = re.match(rb"P5\s+(?:#.*\s+)*(\d+)\s+(\d+)\s+(\d+)\s", out)
    if not m:
        raise RuntimeError("pdftoppm não devolveu PGM")
    lw, lh = int(m.group(1)), int(m.group(2))
    return lw, lh, out[m.end():m.end() + lw * lh]


def caixa(w, h, px):
    """Retângulo com tinta (x0, y0, x1, y1) ou None se a página está em branco."""
    linhas = [i for i in range(h) if min(px[i * w:(i + 1) * w]) < LIMIAR]
    if not linhas:
        return None
    x0, x1 = w, 0
    for i in linhas:
        row = px[i * w:(i + 1) * w]
        e = next(j for j in range(w) if row[j] < LIMIAR)
        d = w - 1 - next(j for j in range(w) if row[w - 1 - j] < LIMIAR)
        x0, x1 = min(x0, e), max(x1, d)
    return x0, linhas[0], x1 + 1, linhas[-1] + 1


def paginas(pdf):
    try:
        info = subprocess.run(["pdfinfo", pdf], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode("latin-1")
        return int(re.search(r"^Pages:\s+(\d+)", info, re.M).group(1))
    except Exception:
        return 1


TAB = bytes(1 if v < LIMIAR else 0 for v in range(256))


def raster_pagina(pdf, n):
    """Devolve lista de linhas (bytes de 72 colunas) já centralizadas, ou [] se em branco."""
    R1 = 72.0
    w, h, px = pgm(pdf, n, R1)
    cx = caixa(w, h, px)
    if not cx:
        return []
    x0, y0, x1, y1 = cx
    larg_pol = (x1 - x0 + 2) / R1                       # largura do conteúdo em polegadas
    dpi = min(DPI_MAX, LARGURA / larg_pol)              # tamanho real se couber; senão encolhe até caber
    k = dpi / R1
    X, Y = max(0, int((x0 - 1) * k)), max(0, int((y0 - 1) * k))
    W = min(LARGURA, int((x1 - x0 + 2) * k) + 1)
    H = int((y1 - y0 + 2) * k) + 1
    w2, h2, px2 = pgm(pdf, n, dpi, X, Y, W, H)
    # aperta de novo na resolução final (a primeira passada é grosseira)
    cx2 = caixa(w2, h2, px2) or (0, 0, w2, h2)
    a, b, c, d = cx2
    largura = c - a
    esq = max(0, (LARGURA - largura) // 2)
    linhas = []
    for i in range(max(0, b - FOLGA), min(h2, d + FOLGA)):
        bits = px2[i * w2 + a:i * w2 + c].translate(TAB)
        row = bytearray(LARGURA // 8)
        for j, v in enumerate(bits):
            if v:
                p = esq + j
                if p < LARGURA:
                    row[p >> 3] |= 0x80 >> (p & 7)
        linhas.append(bytes(row))
    return linhas


def escpos(todas):
    out = bytearray(b"\x1b@")                           # ESC @ (reinicia)
    bl = LARGURA // 8
    for k in range(0, len(todas), 255):                 # blocos de até 255 linhas (GS v 0)
        bloco = todas[k:k + 255]
        n = len(bloco)
        out += b"\x1dv0\x00" + bytes([bl & 255, bl >> 8, n & 255, n >> 8]) + b"".join(bloco)
    out += b"\x1bd\x06"                                 # avança 6 linhas (texto passa da guilhotina)
    out += b"\x1dV\x00"                                 # GS V 0: corte (testado na ICOD PT80KM; GS V 66 não corta nela)
    return bytes(out)


def main():
    a = sys.argv
    if len(a) < 6:
        sys.stderr.write("uso: totem-escpos job user title copies options [arquivo]\n"); return 1
    copias = max(1, int(a[4]) if a[4].isdigit() else 1)
    tmp = None
    if len(a) > 6 and a[6]:
        pdf = a[6]
    else:
        fd, tmp = tempfile.mkstemp(suffix=".pdf"); os.close(fd)
        with open(tmp, "wb") as f:
            f.write(sys.stdin.buffer.read())
        pdf = tmp
    try:
        todas = []
        for n in range(1, paginas(pdf) + 1):
            todas += raster_pagina(pdf, n)
        if not todas:
            log("INFO", "trabalho em branco, nada impresso"); return 0
        dados = escpos(todas)
        for _ in range(copias):
            sys.stdout.buffer.write(dados)
        sys.stdout.flush()
        sys.stderr.write("PAGE: 1 %d\n" % copias)        # conta 1 etiqueta por cópia no page_log do CUPS
        log("INFO", "%d linhas (%.0f mm)" % (len(todas), len(todas) * 25.4 / DPI_MAX))
        return 0
    except Exception as e:
        log("ERROR", repr(e)); return 1
    finally:
        if tmp:
            os.unlink(tmp)


if __name__ == "__main__":
    sys.exit(main())
