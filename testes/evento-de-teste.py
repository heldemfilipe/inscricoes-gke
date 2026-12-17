# Cria o evento de demonstração e de teste de carga: /igreja-teste/retiro-2027/
#
# Mesmo evento do docs/tutorial-evento-de-teste.md, mas por script, e com 300 vagas para o teste de
# carga não esgotar a quota. Roda dentro do pod do Pretix, no shell do Django, sem senha:
#
#   kubectl -n applications exec -i deploy/pretix -c cron -- pretix shell < testes/evento-de-teste.py
#
# Pode rodar de novo: o que já existe é mantido (get_or_create), e só as configurações são reaplicadas.
# Faz o mesmo que o painel faz ao criar organizador e evento (pretix/control/views/main.py).
import datetime
import zoneinfo

from django.conf import settings
from django.db import transaction
from django_scopes import scopes_disabled
from i18nfield.strings import LazyI18nString

from pretix.base.models import Event, Item, Organizer, Quota, Team, User

ORGANIZADOR = 'igreja-teste'
EVENTO = 'retiro-2027'
VAGAS = 300
FUSO = zoneinfo.ZoneInfo('America/Sao_Paulo')
IDIOMA = 'pt-br' if 'pt-br' in dict(settings.LANGUAGES) else 'pt-pt'
PIX = (
    'PIX - chave aleatória (FICTÍCIA, só para demonstração):\n'
    '00000000-0000-0000-0000-000000000000\n'
    'Favorecido: Igreja de Teste\n'
    'Envie o comprovante pelo WhatsApp da secretaria com o código do pedido.'
)


def texto(t):
    return LazyI18nString({IDIOMA: t})


with scopes_disabled(), transaction.atomic():
    org, novo = Organizer.objects.get_or_create(slug=ORGANIZADOR, defaults={'name': 'Igreja de Teste'})
    if novo:
        # Como o painel faz: uma equipe de administradores com o primeiro usuário (o admin)
        equipe = Team.objects.create(
            organizer=org, name='Administradores',
            all_events=True, all_event_permissions=True, all_organizer_permissions=True,
        )
        equipe.members.add(User.objects.order_by('pk').first())

    # Datas fixas: uma sexta e o domingo seguinte
    inicio = datetime.datetime(2027, 3, 12, 19, 0, tzinfo=FUSO)
    ev, novo = Event.objects.get_or_create(
        organizer=org, slug=EVENTO,
        defaults=dict(
            name=texto('Retiro de Jovens 2027 (teste)'),
            currency='BRL',
            date_from=inicio,
            date_to=inicio + datetime.timedelta(days=2, hours=-5),
            location=texto('Sítio de Teste, Cidade Fictícia'),
            testmode=True,
        ),
    )
    if novo:
        plugins = settings.PRETIX_PLUGINS_DEFAULT.split(',') + ['pretix.plugins.banktransfer']
        ev.set_active_plugins(plugins, allow_restricted=plugins)
        ev.save(update_fields=['plugins'])
        ev.checkin_lists.create(name='Padrão', all_products=True)
        ev.set_defaults()

    ev.settings.set('timezone', 'America/Sao_Paulo')
    ev.settings.set('locale', IDIOMA)
    ev.settings.set('locales', [IDIOMA])

    # Produtos e quota: jovens e crianças disputam as mesmas vagas
    quota, _ = Quota.objects.get_or_create(event=ev, name='Vagas do retiro', defaults={'size': VAGAS})
    quota.size = VAGAS
    quota.save()
    for nome, preco in [('Inscrição - Jovem', 350), ('Inscrição - Criança (até 10 anos)', 150)]:
        item = next((i for i in ev.items.all() if str(i.name) == nome), None)
        if item is None:
            item = Item.objects.create(event=ev, name=texto(nome), default_price=preco, admission=True, active=True)
        quota.items.add(item)

    # PIX como transferência bancária, com prazo de 3 dias: pedido não pago expira e a vaga volta
    ev.settings.set('payment_banktransfer__enabled', True)
    ev.settings.set('payment_banktransfer_bank_details_type', 'other')
    ev.settings.set('payment_banktransfer_bank_details', texto(PIX))
    ev.settings.set('payment_term_days', 3)

    # Loja no ar, em modo de teste: os pedidos ficam marcados e podem ser apagados
    ev.testmode = True
    ev.live = True
    ev.save()

    print(f'evento: /{org.slug}/{ev.slug}/  idioma={IDIOMA}  vagas={quota.size}  '
          f'produtos={[(i.pk, str(i.name)) for i in quota.items.all()]}')
