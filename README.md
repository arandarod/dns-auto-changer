# DNS Auto Changer

Aplicativo em Bash para Fedora 45 KDE com NetworkManager e systemd-resolved. Mede o desempenho dos provedores na sua conexão, classifica os resultados e, quando solicitado, configura o DNS de um perfil Wi-Fi ou Ethernet. A interface usa KDialog. O modo automático funciona sem sessão gráfica.

**O NextDNS global continua em DoT com o perfil existente. Os filtros podem ser contornados.** O DNS aplicado à conexão também pode receber consultas e responder primeiro. Um provedor diferente não herda as regras do NextDNS. O programa não grava em `resolved.conf`, nos seus complementos nem em `/etc/resolv.conf`. Veja a [precedência observada no Fedora](docs/precedencia.md).

## Começar

Para examinar a rede e medir DoT antes da instalação, na pasta do projeto, execute como usuário comum

```bash
./dns-auto-changer --status
./dns-auto-changer --benchmark dot
```

Para instalar, use

```bash
sudo ./install.sh
dns-auto-changer --gui
```

O instalador verifica dependências, pede autorização para instalar pacotes ausentes e oferece o agendamento no Crontab do root. A resposta padrão às perguntas é **não**. Sem terminal interativo não há consentimento implícito. Uma reinstalação mantém os cadastros, configurações, backups e agendamento existente. O menu do KDE ganha o atalho **DNS Auto Changer**.

O padrão deste projeto é `DNS_PROTOCOL=dot`, `PROVIDER_CATEGORY=all`, `ALLOW_GLOBAL_NEXTDNS=true` e `AUTO_APPLY=true`. A instalação por si só não troca o DNS. **Executar `--auto` ou autorizar seu agendamento permite a troca na conexão ativa.** Para registrar medições periódicas sem aplicar mudanças, execute `sudo dns-auto-changer --automatic off` antes de agendar.

### Dependências

O núcleo usa Bash, NetworkManager, systemd-resolved em modo stub, iproute, bind-utils com suporte a TLS, Python 3, gawk, coreutils, diffutils e util-linux. A interface usa KDialog, qdbus-qt6 e Polkit. Cronie e logrotate cuidam do agendamento e do log. A medição DoH precisa de curl e `python3-dns` (dnspython). A aplicação DoH exige também `dnscrypt-proxy`. O instalador oferece os dois pacotes opcionais.

## Usar

| Comando | Efeito |
|---|---|
| `dns-auto-changer --gui` | Menu, progresso, ranking, histórico, escolha do provedor, restauração e agenda. Apenas as ações administrativas usam `pkexec`. |
| `dns-auto-changer --status` | Mostra o enlace, UUID, servidores por escopo, servidor atual, protocolos, proteções e último teste. |
| `dns-auto-changer --benchmark` | Mede o protocolo do arquivo de configuração sem aplicar nada. |
| `dns-auto-changer --benchmark classic` | Mede o DNS convencional e os servidores DHCP/RA que o NetworkManager informa. |
| `dns-auto-changer --benchmark doh` | Mede HTTPS. O argumento é temporário e não muda o protocolo de aplicação. |
| `sudo dns-auto-changer --auto` | Executa uma rodada silenciosa e registra a decisão. |
| `sudo dns-auto-changer --apply fastest` | Mede novamente e aplica o vencedor estável do protocolo configurado, por decisão manual. |
| `sudo dns-auto-changer --apply quad9` | Mede apenas os endereços do provedor escolhido, aplica os estáveis por ordem de desempenho e valida a resolução. |
| `sudo dns-auto-changer --restore` | Recupera o DNS original do UUID ativo, incluindo prioridades, domínios, opções de DNS automático e DoT. |
| `sudo dns-auto-changer --dhcp` | Remove os servidores manuais, reativa DNS automático nas duas famílias e volta a herdar a política TLS. Requer fornecimento pela rede. |
| `dns-auto-changer --help` | Mostra os comandos e exemplos. |

A escolha manual ignora os limites de melhoria e a categoria automática. Para migrar de um protocolo funcional a outro, altere `DNS_PROTOCOL` e execute uma aplicação manual. O aplicativo não compara milissegundos de transportes diferentes.

## O que é medido

O [teste Qual Meu IP](https://qual-meu-ip.com/ferramentas/teste-velocidade-dns) mede DoH no navegador e reaproveita a conexão após o aquecimento. O aplicativo mede diretamente cada IP disponível, com o protocolo que será configurado. Os resultados podem diferir do site, que usa o endereço resolvido para o nome HTTPS e não necessariamente o IP mostrado na lista.

1. O aplicativo sorteia a ordem dos destinos e executa até oito lotes simultâneos. Cada par de IP e endpoint usa um lote por protocolo. Se um destino também for o DNS atual, as duas linhas usam as mesmas amostras. Perfis com nomes TLS ou URLs diferentes são medidos separadamente.
2. Cada lote começa com um aquecimento descartado. Na configuração padrão, seguem-se cinco pares de consultas A. Os nomes populares são `www.google.com`, `www.youtube.com`, `www.whatsapp.com`, `www.instagram.com` e `www.globo.com`. A lista se repete para testes maiores. Cada segunda consulta usa um nome aleatório inédito sob `example.com`.
3. Para os nomes populares, exige-se resposta A positiva, inclusive após redirecionamento CNAME. Para nomes aleatórios, aceita-se NXDOMAIN ou NOERROR sem dados, com SOA de example.com. O relatório distingue timeout, resposta inválida e erro de resolução ou transporte.
4. A nota de **cada IP** é a média entre a mediana das consultas populares e a mediana das aleatórias. Cada grupo precisa de maioria de respostas válidas. A tolerância a falhas também se aplica por endereço. O IP de reserva não entra na nota do primário.
5. O IP estável de menor nota vence. O modo automático considera apenas endereços sem falhas e respeita a categoria autorizada. O segundo IP mais rápido sem falhas do mesmo provedor fica de reserva. Se só um endereço for elegível, o aplicativo usa apenas esse endereço. Nunca completa o par com outro provedor.
6. Para DNS convencional e DoT, o par usa a família do vencedor. Isso evita perder a ordem quando o NetworkManager separa as listas IPv4 e IPv6. O aplicativo verifica a ordem no resolved e, se houver um servidor atual informado após a consulta, confirma que é o primário escolhido. O resolved ainda pode trocar de servidor posteriormente se detectar problemas. No DoH, o proxy pode usar as duas famílias e escolhe o mais rápido com seu próprio estimador entre os IPs aprovados.
7. O DNS do enlace e o global aparecem como referências separadas. O asterisco marca o endereço em uso pelo resolved. Só servidores do protocolo selecionado concorrem. DHCP/RA sem endpoint criptografado só concorre em `classic`.

O termo **cache reduzido** expressa uma intenção. Um nome popular pode não estar em cache. Cache negativo, NSEC/NSEC3, políticas do resolvedor e a [RFC 8198](https://www.rfc-editor.org/rfc/rfc8198.html) permitem sintetizar respostas sem chegar ao autoritativo. O teste envia apenas nomes de teste aos provedores, expondo a eles o IP de origem. Filtros que bloqueiem os nomes populares podem aumentar o percentual de falhas.

| Modo | Medição | Aplicação ao enlace |
|---|---|---|
| `classic` | `dig` na porta 53, incluindo eventual resposta por TCP | IPs do provedor e DoT desativado nesse enlace. O tráfego desse caminho não é criptografado. |
| `dot` | Um lote [dig com +keepopen](https://bind9.readthedocs.io/en/stable/manpages.html) por IP, TLS na porta 853 e validação do certificado | NetworkManager com `IP#nome` e `connection.dns-over-tls=2` (estrito). |
| `doh` | Um processo curl por endereço, consultas HTTPS sequenciais, validação de certificado e mensagens [RFC 8484](https://www.rfc-editor.org/rfc/rfc8484.html) verificadas pelo dnspython | Proxy DoH local em `127.0.0.58:53` ou `[::1]:53` se IPv4 estiver desabilitado. A [estratégia first](https://github.com/DNSCrypt/dnscrypt-proxy/blob/master/dnscrypt-proxy/example-dnscrypt-proxy.toml) prioriza o servidor com menor latência estimada pelo proxy. |

O dig informa `Query time` em microssegundos. O curl informa o tempo total de cada transferência. Em DoT e DoH a conexão aberta no aquecimento é reutilizada enquanto o servidor a mantiver aberta. Reconexões podem afetar amostras posteriores. IPv4 e IPv6 indicam o transporte até o servidor. Famílias sem rota padrão ficam de fora.


## Configurar

Edite `/etc/dns-auto-changer/config.conf` com `sudoedit`. Use uma chave por linha, valores sem aspas e comentários em linhas próprias. O programa rejeita chaves desconhecidas, ausentes ou repetidas, não interpreta o arquivo como shell e relê os valores a cada execução.

| Chave | Padrão | Valores e efeito |
|---|---|---|
| `BENCHMARK_INTERVAL` | 30 | Minutos. Use o menu ou `--schedule` para atualizar também o Crontab. |
| `QUERIES_PER_SERVER` | 10 | Número par de 2 a 100, dividido igualmente entre os dois tipos. |
| `QUERY_TIMEOUT` | 2 | Segundos de 1 a 30. O dig tem ainda uma margem de 1 s para encerrar o processo. |
| `MIN_IMPROVEMENT_PERCENT` | 15 | Percentual mínimo de redução da latência, entre 0 e 100. |
| `MIN_IMPROVEMENT_MS` | 5 | Redução absoluta mínima, entre 0 e 99999 ms. |
| `MAX_FAILURE_PERCENT` | 0 | Limite por IP no ranking, de 0 a 100. |
| `AUTO_APPLY` | true | `false` mantém apenas medições no modo automático. |
| `IPV4_ENABLED` e `IPV6_ENABLED` | true | Escolhem famílias DNS. Pelo menos uma deve estar habilitada. Não desativam IP na interface. |
| `DNS_PROTOCOL` | dot | `classic`, `dot` ou `doh`. |
| `PROVIDER_CATEGORY` | all | `all`, `none`, `security`, `privacy`, `content`, `custom` ou `isp`. |
| `ALLOW_FILTER_DOWNGRADE` | false | Protege a passagem automática de um filtro conhecido no enlace para um serviço sem filtro ou de política desconhecida. |
| `PROTECT_VPN` e `PROTECT_PRIVATE_DNS` | true | Bloqueiam, por padrão, a troca automática em VPN e DNS manual/privado não gerenciado. |
| `ALLOW_GLOBAL_NEXTDNS` | true | Permite a coexistência com um perfil NextDNS global estrito reconhecido. `false` impede trocar o enlace na presença desse perfil. |

O modo automático exige as duas melhorias simultaneamente, calculadas sobre a nota do **IP em uso no enlace**. Se o resolved não identificar esse IP, vale o primeiro da lista. Para o proxy DoH, usa-se a melhor nota saudável dos destinos configurados, pois o resolved enxerga apenas o proxy. Uma falha do IP de referência dispensa as melhorias mínimas. Uma reserva lenta, sozinha, não dispara a troca. Um candidato ainda precisa estar autorizado e sem falhas. Ausência de conexão ou de referência mensurável, VPN protegida, indícios de 802.1X, rede corporativa, domínio de pesquisa ou roteamento, prioridade especial, DNS global desconhecido e múltiplos enlaces DNS impedem a troca automática. A classificação é heurística. O programa não consegue reconhecer toda rede corporativa ou túnel externo.

### Provedores

O arquivo `/etc/dns-auto-changer/providers.conf` contém sete campos por linha, separados por `|`. Cada linha define identificador, nome público, categoria, IPv4, IPv6, host DoT e URL DoH. Use vírgula para separar IPs e `-` se um campo de endereços ou protocolo estiver indisponível. São aceitos de um a oito IPs distintos. Para DoH e DoT, os IPs precisam atender ao endpoint informado com certificado válido.

| Cadastro | Perfil e fonte |
|---|---|
| `cloudflare` | Sem filtro, [Cloudflare](https://developers.cloudflare.com/1.1.1.1/infrastructure/network-operators/) |
| `google` | Sem filtro, [endereços](https://developers.google.com/speed/public-dns/docs/using) e [transportes](https://developers.google.com/speed/public-dns/docs/secure-transports) |
| `quad9` | Segurança, [Quad9](https://docs.quad9.net/services/) |
| `nextdns` | Endpoint público compartilhado, [código oficial NextDNS](https://github.com/nextdns/nextdns/blob/master/run.go). O perfil global aparece à parte. |
| `clean`, `clean_family` | Filtro de segurança ou familiar, [CleanBrowsing](https://cleanbrowsing.org/filters/) |
| `adguard` | Publicidade e rastreamento, [AdGuard DNS](https://adguard-dns.io/en/public-dns.html) |
| `opendns` | Política dependente de serviço/conta, [Cisco](https://umbrella.cisco.com/blog/enhancing-support-dns-encryption-with-dns-over-https) |
| `controld` | Perfil gratuito p0 sem filtro, [Control D](https://docs.controld.com/docs/free-dns) |
| `dhcp` | Obtido do NetworkManager. Pode apontar para o roteador. Use `--dhcp` para acompanhar mudanças da concessão, pois selecionar o candidato em modo convencional grava os IPs medidos. |

**NextDNS individual.** A configuração global já existente não precisa ser cadastrada. Para acrescentar outro perfil, use `sudoedit /etc/dns-auto-changer/providers.private.conf` e restrinja o arquivo ao root com `sudo chmod 600 /etc/dns-auto-changer/providers.private.conf`. Exemplo com identificador fictício, que deve ser substituído nos dois endpoints pelos dados de [configuração da conta](https://my.nextdns.io/).

```text
casa|Perfil da casa|custom|45.90.28.0,45.90.30.0|2a07:a8c0::,2a07:a8c1::|abcdef.dns.nextdns.io|https://dns.nextdns.io/abcdef
```

O arquivo privado só entra nas medições de quem puder lê-lo. Identificadores e títulos do cadastro aparecem nos relatórios. Nunca use o código do perfil nesses campos. O programa omite nomes TLS e URLs das saídas e não aplica o perfil individual em DNS clássico. O nome TLS de um perfil aplicado permanece visível ao sistema, inclusive em ferramentas administrativas do NetworkManager e do resolved.

## Agendar, restaurar e remover

```bash
sudo dns-auto-changer --schedule 30
sudo dns-auto-changer --automatic off
sudo dns-auto-changer --automatic on
sudo dns-auto-changer --schedule off
```

O menu oferece as mesmas ações. Os intervalos aceitos são 1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30 ou 60 minutos para manter espaçamento regular no Cron. A entrada de 30 minutos é

```cron
*/30 * * * * /usr/local/bin/dns-auto-changer --auto # dns-auto-changer
```

O Crontab é o do root. A entrada do programa é substituída sem duplicação. O serviço `crond` precisa estar ativo. `flock` evita sobreposição e descarta a segunda execução. A interface gráfica não roda como root.

Antes da primeira alteração, o programa guarda os campos DNS do perfil em `/var/lib/dns-auto-changer/private/<UUID>/original/`. O diretório `rollback/` guarda a alteração imediatamente anterior. Antes de gravar, o programa confirma o UUID, os parâmetros DNS e as famílias ativas. Usa `nmcli device reapply` sem derrubar a interface ou reiniciar o NetworkManager. Confere os servidores e o modo TLS no resolved, consulta sem cache forçando o enlace escolhido e testa a resolução do sistema. Se a aplicação falhar, tenta restaurar o perfil anterior e registra o resultado. Em caso de falha de rollback, confira o perfil manualmente e o backup antes de repetir.

A configuração DoH usa uma unidade systemd exclusiva, com credencial privada e [DNS stamps](https://dnscrypt.info/stamps-specifications/) fixos para os IPs medidos. Só esse protocolo requer um processo adicional persistente. O programa admite um perfil DoH gerenciado por máquina de cada vez. Restaure esse perfil antes de aplicar DoH em outro. A porta local precisa estar livre. A configuração global padrão do dnscrypt-proxy não é usada.

Para encerrar a automação e voltar ao estado original, execute

```bash
sudo dns-auto-changer --schedule off
sudo dns-auto-changer --restore
sudo ./uninstall.sh
```

O desinstalador também remove a agenda e oferece restauração por UUID. Ele preserva cadastros, logs e backups e impede a remoção do proxy enquanto um perfil depender dele. Conexões inativas restauradas só serão validadas quando reativadas.

### Diagnóstico

- O log administrativo fica em `/var/log/dns-auto-changer.log`, modo 0600, com rotação semanal e oito arquivos antigos. Para ler, use `sudo tail -n 80 /var/log/dns-auto-changer.log`.
- O último relatório e o histórico recente por UUID em `/var/lib/dns-auto-changer/` são acessíveis aos usuários locais. Eles incluem IPs DNS, dispositivo e UUID. Os dados para restauração ficam em subdiretório privado.
- Os testes de usuário gravam em `${XDG_STATE_HOME:-$HOME/.local/state}/dns-auto-changer/`. A interface combina o histórico local com os resultados administrativos recentes do perfil ativo.

Veja os [resultados e limites da validação](docs/testes.md).

