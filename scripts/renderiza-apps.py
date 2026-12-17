#!/usr/bin/env python3
"""Renderiza tudo o que o Argo CD aplicaria, a partir das próprias Applications.

    make render                      (ou: python3 scripts/renderiza-apps.py [pasta de saída])

1. Renderiza o chart gitops/apps (app-of-apps) com valores de exemplo no lugar dos que vêm do
   Terraform (repositório, domínio, IP e bucket).
2. Para cada Application, roda o helm template como o Argo CD faria:
   - chart de terceiro: repositório, chart e versão da Application, com os values do Git
     ($values/...) e o valuesObject;
   - chart próprio (pasta com Chart.yaml): helm lint e helm template com o valuesObject;
   - pasta de manifests simples: os arquivos .yaml, com "---" entre eles.
3. Grava um arquivo por Application em .render/ (mais apps.yaml, o próprio app-of-apps).

Assim, versões, repositórios e caminhos ficam só nas Applications: o CI (kubeconform, promtool,
amtool) valida o mesmo que vai para o cluster, sem uma segunda lista para manter igual.

Só biblioteca padrão e o helm. Para ler YAML usa o PyYAML se existir; senão, o yq.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
SAIDA = Path(sys.argv[1]) if len(sys.argv) > 1 else RAIZ / ".render"

# No cluster, estes valores vêm do Terraform (terraform/platform/charts/root)
VALORES_TERRAFORM = {
    "repoURL": "https://exemplo.invalid/repo.git",
    "domain": "exemplo.duckdns.org",
    "ingressIP": "10.0.0.1",
    "backupBucket": "exemplo-pg-backups",
}


# Falhas de rede ao baixar um chart (504 do GitHub Releases, conexão caída): passam sozinhas.
# Só essas são repetidas; erro de valor ou de template falha na hora.
FALHA_DE_REDE = re.compile(
    r"failed to fetch|cannot be reached|timed? ?out|Time-out|connection (reset|refused)|"
    r"unexpected EOF|TLS handshake|no such host|50[0234] ",
    re.IGNORECASE,
)


def helm(*args, tentativas=1):
    for tentativa in range(1, tentativas + 1):
        r = subprocess.run(["helm", *args], capture_output=True, text=True, encoding="utf-8")
        if r.returncode == 0:
            return r.stdout
        if tentativa < tentativas and FALHA_DE_REDE.search(r.stderr):
            espera = 5 * 2 ** (tentativa - 1)
            print(f"  falha de rede, nova tentativa em {espera} s: {r.stderr.strip()}", file=sys.stderr)
            time.sleep(espera)
            continue
        sys.exit(f"helm {' '.join(args)}\n{r.stderr}")


def documentos(texto):
    """Documentos de um YAML com vários '---'."""
    try:
        import yaml
    except ImportError:
        r = subprocess.run(["yq", "-o=json", "-I=0", "."], input=texto, capture_output=True,
                           text=True, encoding="utf-8", check=True)
        return [json.loads(linha) for linha in r.stdout.splitlines() if linha.strip() not in ("", "null")]
    return [d for d in yaml.safe_load_all(texto) if d]


def arquivo_de_valores(pasta, valores):
    """valuesObject em arquivo (JSON também é YAML válido)."""
    f = Path(pasta) / f"valores-{len(os.listdir(pasta))}.json"
    f.write_text(json.dumps(valores), encoding="utf-8")
    return ["-f", str(f)]


def renderiza(app, tmp):
    nome = app["metadata"]["name"]
    destino = app["spec"]["destination"]["namespace"]
    fontes = app["spec"].get("sources") or [app["spec"]["source"]]
    fonte = next(f for f in fontes if "ref" not in f)  # a fonte "values" só empresta os arquivos
    h = fonte.get("helm", {})
    release = h.get("releaseName", nome)
    valores = arquivo_de_valores(tmp, h["valuesObject"]) if "valuesObject" in h else []

    if "chart" in fonte:
        for vf in h.get("valueFiles", []):
            valores += ["-f", str(RAIZ / vf.removeprefix("$values/"))]
        return helm("template", release, fonte["chart"], "--repo", fonte["repoURL"],
                    "--version", str(fonte["targetRevision"]), "-n", destino, *valores, tentativas=4)

    pasta = RAIZ / fonte["path"]
    if (pasta / "Chart.yaml").exists():
        helm("lint", str(pasta), *valores)
        return helm("template", release, str(pasta), "-n", destino, *valores)
    return "".join("---\n" + f.read_text(encoding="utf-8") for f in sorted(pasta.glob("*.yaml")))


def main():
    shutil.rmtree(SAIDA, ignore_errors=True)
    SAIDA.mkdir(parents=True)
    sets = ",".join(f"{k}={v}" for k, v in VALORES_TERRAFORM.items())
    helm("lint", str(RAIZ / "gitops/apps"), "--set", sets)
    raiz = helm("template", "root", str(RAIZ / "gitops/apps"), "--set", sets)
    (SAIDA / "apps.yaml").write_text(raiz, encoding="utf-8")

    with tempfile.TemporaryDirectory() as tmp:
        # Lista de repositórios do Helm vazia e só deste render: um repositório velho ou sem cache
        # na máquina de quem roda faria o "helm template --repo" falhar
        os.environ["HELM_REPOSITORY_CONFIG"] = os.path.join(tmp, "repositories.yaml")
        os.environ.setdefault("HELM_REPOSITORY_CACHE", os.path.join(tmp, "cache"))
        for app in documentos(raiz):
            if app.get("kind") != "Application":
                continue
            nome = app["metadata"]["name"]
            (SAIDA / f"{nome}.yaml").write_text(renderiza(app, tmp), encoding="utf-8")
            print(f"  {nome}")
    print(f"Renderizado em {SAIDA}")


if __name__ == "__main__":
    main()
