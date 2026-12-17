// Teste de carga: a abertura das inscrições, quando todo mundo entra ao mesmo tempo.
//
// Cada usuário virtual abre a página do evento e coloca 1 inscrição no carrinho. Isso reserva a
// vaga na quota: escreve no banco e passa pela fila de tarefas no Valkey, que é o caminho mais
// pesado do Pretix. Depois esvazia o carrinho, para a vaga voltar e a quota não esgotar. Nenhum
// pedido é criado.
//
//   make carga                 (ou: k6 run -e URL=https://.../igreja-teste/retiro-2027 testes/carga/abertura-inscricoes.js)
//
// Precisa do evento de teste: testes/evento-de-teste.py
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Rate, Trend } from 'k6/metrics';

const URL = __ENV.URL;
if (!URL) throw new Error('Defina URL, por exemplo: -e URL=https://inscricoes.exemplo.org/igreja-teste/retiro-2027');

// Timeout curto: durante uma falha, o usuário desiste antes dos 60 s padrão do k6
const TIMEOUT = '15s';

const carrinhoOk = new Rate('carrinho_ok');
const tempoCarrinho = new Trend('tempo_carrinho', true);

// PERFIL=continuo: carga constante e menor (USUARIOS, padrão 20, por DURACAO, padrão 15m), para
// medir quanto tempo o site fica fora durante os experimentos de falha
const continuo = {
  executor: 'constant-vus',
  vus: Number(__ENV.USUARIOS || 20),
  duration: __ENV.DURACAO || '15m',
};

export const options = {
  // O cookie de sessão vale para o usuário virtual inteiro: um carrinho por usuário, não por volta
  noCookiesReset: true,
  scenarios: __ENV.PERFIL === 'continuo' ? { continuo } : {
    abertura: {
      executor: 'ramping-vus',
      stages: [
        { duration: '1m', target: 30 },   // primeiros a chegar
        { duration: '2m', target: 100 },  // pico: o link foi enviado no grupo da igreja
        { duration: '4m', target: 100 },  // pico sustentado
        { duration: '1m', target: 0 },
      ],
      gracefulRampDown: '30s',
    },
  },
  // Os mesmos limites dos alertas (PretixErros5xx: 5%, PretixLento: p95 de 2 s)
  thresholds: {
    http_req_failed: ['rate<0.05'],
    'http_req_duration{pagina:evento}': ['p(95)<2000'],
    carrinho_ok: ['rate>0.95'],
  },
};

function csrf(res) {
  const m = (res.body || '').match(/name="csrfmiddlewaretoken" value="([^"]+)"/);
  return m ? m[1] : null;
}

export default function () {
  // 1. Página do evento
  const pagina = http.get(`${URL}/`, { tags: { pagina: 'evento' }, timeout: TIMEOUT });
  const token = csrf(pagina);
  const item = ((pagina.body || '').match(/name="item_(\d+)"/) || [])[1];
  if (!check(pagina, { 'evento: 200': (r) => r.status === 200, 'evento: tem produto': () => !!token && !!item })) {
    carrinhoOk.add(false);
    sleep(1);
    return;
  }
  sleep(Math.random() * 2 + 1); // tempo para escolher

  // 2. Põe 1 inscrição no carrinho. O Pretix processa numa tarefa em segundo plano (Celery, fila
  // no Valkey) e responde com uma página de espera até a tarefa terminar.
  const inicio = Date.now();
  const params = { headers: { Referer: `${URL}/` }, tags: { pagina: 'carrinho' }, timeout: TIMEOUT };
  let res = http.post(`${URL}/cart/add`, { csrfmiddlewaretoken: token, [`item_${item}`]: '1' }, params);
  for (let i = 0; i < 20 && res.status === 200 && res.url.includes('async_id'); i++) {
    sleep(0.5);
    res = http.get(res.url, params);
  }
  const ok = res.status === 200 && !res.url.includes('async_id') && (res.body || '').includes('cart-row');
  carrinhoOk.add(ok);
  tempoCarrinho.add(Date.now() - inicio);
  check(res, { 'carrinho: inscrição reservada': () => ok });

  // 3. Esvazia o carrinho: a vaga volta para a quota
  const t2 = csrf(res);
  if (t2) http.post(`${URL}/cart/clear`, { csrfmiddlewaretoken: t2 }, { headers: { Referer: `${URL}/` }, tags: { pagina: 'limpar' }, timeout: TIMEOUT });
  sleep(Math.random() * 3 + 2);
}
