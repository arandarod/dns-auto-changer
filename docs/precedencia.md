# NextDNS global e DNS da conexão

**Manter o perfil do NextDNS configurado globalmente não garante que ele filtre todas as consultas.** Depois de uma troca, o computador terá dois caminhos possíveis para resolução. Um deles continuará usando o perfil atual pela porta 853. O outro usará o provedor escolhido no perfil da conexão.

## Priorizar o NextDNS no Fedora

Com o aplicativo instalado, NextDNS global em DoT estrito e sem rotas concorrentes, execute na raiz do projeto:

```bash
sudo ./nextdns-prioridade.py
./nextdns-prioridade.py --verificar
```

O comando atualiza os módulos de rede, leitura e benchmark da instalação, cria apenas a rota `Domains=~.` em `/etc/systemd/resolved.conf.d/90-dns-auto-changer-nextdns.conf` e reinicia o systemd-resolved. Confere os endereços, nomes TLS e protocolo anteriores e consulta o serviço externo test.nextdns.io por HTTPS. Se a validação falhar, remove a nova rota e reinicia o serviço. A atualização dos módulos permanece. Para remover a prioridade antes de desinstalar, use `sudo ./nextdns-prioridade.py --desativar`.

A troca automática continua escolhendo o DNS da conexão. As consultas comuns usam o NextDNS e não ganham a velocidade do vencedor. Se o NextDNS falhar, essas consultas podem falhar. Não há troca intencional para DNS sem filtro. O benchmark, a validação por interface, aplicativos com DNS próprio e rotas mais específicas podem usar outros caminhos. Outra rota `~.` no enlace pode reintroduzir a concorrência. Confira novamente após conectar uma VPN ou trocar de rede.

## Como o systemd-resolved escolhe

A [documentação de roteamento do systemd-resolved](https://www.freedesktop.org/software/systemd/man/latest/systemd-resolved.service.html) define a escolha por escopo. Para nomes DNS unicast, depois de considerar respostas locais e cache, valem as seguintes regras.

| Situação | Destino da consulta |
|---|---|
| Há um domínio de pesquisa ou de roteamento que corresponde ao nome | O sufixo com mais rótulos vence. Por exemplo, `~corp.example` tem precedência sobre `~.` ao consultar `host.corp.example`. |
| Vários escopos compartilham a melhor correspondência | Todos os escopos correspondentes podem ser consultados em paralelo. |
| Nenhum domínio corresponde | O resolved consulta os servidores globais e os enlaces com rota DNS padrão. |
| O enlace tem exclusivamente `~.` e o global não tem uma rota equivalente | Esse enlace capta as consultas sem uma rota mais específica. A situação inversa favorece o global. |
| Nenhum servidor global ou enlace elegível está disponível | O resolved pode recorrer aos servidores de contingência, conforme a configuração. |

Em escopos concorrentes prevalece a primeira resposta bem-sucedida. Dentro de um escopo o resolved normalmente conserva um servidor até detectar problemas. O segundo IP atua como alternativa. O campo **em uso** identifica o servidor atual do escopo. Ele não prova que uma consulta específica tenha sido respondida por esse IP.

O NextDNS global não funciona como uma segunda etapa de filtragem do resultado do provedor da conexão. Uma resposta pública válida pode chegar antes, ou ser aceita quando o filtro retorna um erro negativo. Mesmo quando o NextDNS fornece a resposta utilizada, o outro resolvedor pode ter recebido o nome consultado. DoT protege o transporte até o servidor escolhido, sem transferir as regras, listas, bloqueios ou logs do perfil para outro provedor.

O aplicativo deixa os domínios de roteamento e as prioridades existentes intactos ao trocar de provedor. Não acrescenta `~.`, não define um DNS global e não tenta transformar o NextDNS em servidor de contingência. Alterar a prioridade DNS do NetworkManager não é uma garantia de que o resolved escolherá o global para todos os nomes. Consulte [resolved.conf](https://www.freedesktop.org/software/systemd/man/latest/resolved.conf.html) e [propriedades do NetworkManager](https://networkmanager.dev/docs/api/latest/nm-settings-nmcli.html).

## O que foi observado em 12/12/2026

A inspeção foi feita no Fedora 45 KDE com NetworkManager 1.58.1 e systemd 262.2, antes de instalar ou aplicar qualquer mudança.

- O NetworkManager informou o modo `systemd-resolved` e o sistema usava o stub local. Havia um único Wi-Fi com rota padrão IPv4. Não havia rota padrão IPv6.
- O resolved informou um perfil global NextDNS com quatro endereços, nome de autenticação do perfil e `DNSOverTLS=yes`. O identificador foi omitido.
- O enlace tinha `DefaultRoute=yes`, DNS do roteador recebido via DHCP e DoT efetivo herdado da configuração global. A opção TLS do perfil do NetworkManager era `-1` (herdar). O global e o enlace não tinham domínios de roteamento ou busca.
- Uma consulta A sem cache e sem restrição de interface teve sucesso. Foi observada uma conexão TCP estabelecida com `45.90.30.0:853` do NextDNS. A consulta forçada exclusivamente pelo Wi-Fi falhou. Uma consulta direta DoT ao roteador recebeu recusa de conexão. O roteador respondeu na porta 53 durante o teste convencional.
- A combinação é compatível com o caminho global funcionando e o servidor do enlace indisponível em DoT. A etiqueta de interface que acompanha um endereço resolvido, isoladamente, não identifica o servidor de origem. Não foi feita captura de tráfego nem uma troca real para provocar o contorno de um filtro.

Com um DNS público funcional no enlace, essas mesmas regras permitem que ele concorra com o NextDNS global. **O risco de contorno existe por definição do roteamento.** O vencedor do benchmark é o destino configurado para o enlace, não uma promessa sobre qual resolvedor responderá a cada aplicação.

## Como conferir depois da instalação

Comandos de leitura que não mostram o nome TLS do perfil nos relatórios do aplicativo

```bash
dns-auto-changer --status
resolvectl domain
resolvectl default-route
resolvectl dnsovertls
resolvectl --cache=no --stale-data=no --protocol=dns -t A query example.org.
```

Para comparar o caminho do enlace, obtenha o nome da interface em `--status` e use, por exemplo,

```bash
resolvectl -i wlp2s0 --cache=no --stale-data=no --protocol=dns -t A query example.org.
```

O teste por interface ajuda a detectar um servidor do enlace inoperante, mesmo se o NextDNS continuar resolvendo pelo caminho global. `resolvectl status` e `resolvectl dns` podem mostrar o identificador do perfil. Oculte-o antes de compartilhar qualquer saída.

A exceção padrão reconhece um conjunto global DoT estrito, com um único nome de perfil sob `dns.nextdns.io` e IPs compartilhados oficiais. Outros perfis globais são protegidos. A validação confere o conjunto global de IPs, nomes TLS e modo de criptografia antes e depois da mudança. A troca automática não edita arquivos do resolved. O perfil do NetworkManager é alterado apenas em campos DNS e recebe [device reapply](https://networkmanager.dev/docs/api/latest/nmcli.html).

Confira as rotas antes de confiar nos filtros. Desativar a automação por si só não desfaz uma troca anterior. Navegadores com DoH próprio, aplicativos que consultam servidores diretamente e VPNs podem adotar caminhos independentes do resolved.

