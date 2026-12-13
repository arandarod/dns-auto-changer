# Validação no Fedora 45 KDE

Testes executados em 12/12/2026. Não houve instalação no sistema, gravação no Crontab real, alteração de DNS, edição das configurações globais do NextDNS nem reinício de serviço do sistema.

## Medições reais depois da correção

Estas medições são históricas. O CleanBrowsing Family foi removido da lista padrão após os testes. O CleanBrowsing Security continua disponível.

Cada rodada foi executada no Wi-Fi com IPv4, uma consulta de aquecimento descartada e dez medições por IP. Os números valem para esta rede e horário. As classificações são independentes por protocolo.

| Horário local | Protocolo | Vencedor | IP | Cache (ms) | Cache reduzido (ms) | Nota (ms) |
|---|---|---|---|---:|---:|---:|
| 04:05:38 PM | DoT | AdGuard DNS | 94.140.15.15 | 16,527 | 18,671 | 17,599 |
| 04:05:50 PM | DoH | CleanBrowsing Family | 185.228.168.168 | 15,939 | 19,477 | 17,708 |
| 04:06:12 PM | Clássico | OpenDNS | 208.67.222.222 | 19,261 | 25,502 | 22,381 |

Os três vencedores tiveram zero falhas. O Control D falhou em DoT nesta rede e teve timeouts em um endereço no teste convencional. O roteador recusou DoT. Essas ocorrências não indicam indisponibilidade geral dos serviços. Foram preservados os [resultados por IP](medicoes.txt) sem os identificadores locais.

### Diferença em relação ao teste no navegador

O CleanBrowsing Security da captura é um perfil diferente do CleanBrowsing Family. Abaixo estão as notas de cada endereço do **Security**. O segundo IP é mais lento nesta rota. Antes da correção, a nota dele também pesava na classificação do primeiro.

| IP | DoT (ms) | DoH (ms) | Convencional (ms) |
|---|---:|---:|---:|
| 185.228.168.9 | 21,906 | 22,512 | 23,942 |
| 185.228.169.9 | 153,089 | 152,248 | 149,516 |

Em uma comparação separada, o primeiro IP marcou 22,19 ms no DoH com conexão reutilizada e 89,32 ms com uma nova conexão por consulta. A versão revisada usa um processo por destino. Ao acompanhar um lote real para 185.228.169.9 com `ss`, foram observadas 23 amostras de conexão estabelecida na porta 853 e 22 na porta 443. Houve uma única porta TCP local distinta em cada lote e dez respostas válidas em cada protocolo. Essa observação confirma a reutilização nessa execução. O servidor pode encerrar a conexão em outras circunstâncias.

Os pacotes opcionais python3-dns e dnscrypt-proxy foram verificados por assinatura e extraídos temporariamente. A rodada DoH e a suíte completa usaram um ambiente virtual temporário com o dnspython do Fedora.


## Testes reproduzíveis

Na raiz do projeto, execute

```bash
./tests/run.sh
shellcheck -x dns-auto-changer install.sh uninstall.sh tests/run.sh tests/mock
desktop-file-validate dns-auto-changer.desktop
```

A suíte usa `unshare --user --map-root-user` para simular root quando iniciada pelo usuário comum. Requer suporte a namespaces de usuário. A instalação é feita em uma árvore temporária, e os comandos de rede, alteração de perfil, Crontab, systemd e consultas do teste são substituídos por simuladores nessa cópia. Os dados sintéticos de latência servem exclusivamente para conferir o algoritmo.

Passaram os 21 grupos de testes. Sem o pacote opcional `python3-dns`, o teste integrado do DoH é sinalizado como não executado.

1. Instalação idempotente e permissões.
2. Mediana com pico, média, limites simultâneos e proteção de categorias.
3. Wi-Fi e Ethernet, UUID, DNS global e enlace.
4. Configuração, IPs e argumentos inválidos.
5. Sem conexão, VPN, split DNS, DNS privado, rede corporativa.
6. Concorrência com flock.
7. Crontab sem duplicações, alteração e remoção.
8. Um processo dig por destino, TLS persistente, aquecimento descartado e CNAME válido.
9. Ranking, leitura sem aplicação e detecção IPv6.
10. O IP lento não altera a nota do primário.
11. Timeout, resposta inválida, indisponibilidade e exclusão.
12. Troca automática no ambiente reduzido do Cron, sem modificar o NextDNS global.
13. Referência do resolved por IP ativo e reutilização de amostras.
14. Reordenação quando o IP de reserva é o mais rápido.
15. Reserva instável omitida e escolha do próximo provedor elegível.
16. Rollback quando o resolved não confirma o primário medido.
17. Backup por UUID, rollback e restauração.
18. Substituição por falha do atual e retorno ao DHCP.
19. DoH em lote, uma chamada curl por IP, ordem medida e proxy simulado.
20. DNS convencional sem modificar DoT global.
21. Desinstalação idempotente.

## Verificações complementares e limites

- Bash em modo de verificação, ShellCheck 0.11.0, validação do arquivo desktop e compilação dos auxiliares Python. Sintaxe de Crontab conferida com `crontab -T`. Configuração de rotação conferida em modo de diagnóstico com arquivo de estado temporário.
- O próprio NetworkManager aceitou os campos IPv4/IPv6, nomes TLS e modo estrito em `nmcli --offline`. O dig rejeitou um nome TLS incompatível com o certificado.
- Uma barra de progresso do KDialog foi aberta em sessão D-Bus isolada e tela virtual. O valor gravado pelo qdbus-qt6 foi lido de volta e a barra fechada. Não foi feita uma sessão gráfica completa com autorização real pelo Polkit.
- A unidade systemd foi verificada em árvore temporária com o executável do pacote Fedora. O dnscrypt-proxy aceitou a estratégia `first` na configuração gerada e encaminhou uma consulta real ao Google por DoH usando uma porta local temporária alta. Não foi iniciado como serviço privilegiado na porta 53.
- Nenhum teste de aplicação gravou no perfil real. Reaplicação ao vivo, rollback real, conectividade IPv6 externa, execução pelo daemon Cron, regras SELinux para o proxy e inicialização após reinício continuam sem validação de ponta a ponta. A [verificação de precedência](precedencia.md) foi somente de leitura.

