# Política de Privacidade: mudanças para as buscas e o "Enviar dados de uso"

Rascunho para publicar em site.medodelirioios.com **antes** de lançar a versão 14.1 do app, a primeira que envia as buscas. Os números das seções são os da política atual (última atualização em 11/12/2026).

## Topo: tabela de alterações

Atualize "Última atualização" e acrescente a linha:

| Data de Alteração | Versão do App | Resumo das Alterações |
|---|---|---|
| DD/MM/AA | 14.1 | Informa que os termos buscados no App passam a ser enviados e ficam ligados ao identificador de instalação por cerca de 24 horas (seções 2.3, 2.4, 2.6, 4 e 8). Explica que as métricas de uso são ligadas ao identificador de instalação (seções 2.4, 4 e 8). Adiciona a opção de desligar o envio de dados de uso (seções 2.4, 2.7 e 11). Inclui as estatísticas de reprodução na seção 2.4. Informa que o nome das reações fixadas e desafixadas é enviado (seções 2.3 e 2.4). Informa que o sinal periódico de atividade diz se o envio de dados de uso está ligado (seções 2.4 e 11). |

## 2.3 Dados armazenados localmente

Troque "Buscas recentes" por:

> - Lista de buscas recentes (os termos buscados também são enviados ao nosso servidor, como explica a seção 2.4)

E troque "Reações fixadas" por:

> - Reações fixadas (quando você fixa ou desafixa uma reação, o nome dela também é enviado ao nosso servidor, como explica a seção 2.4)

## 2.4 Dados enviados ao nosso servidor

Em "Métricas de uso", troque "Telas visualizadas e ações realizadas (de forma agregada)" por:

> - Telas visualizadas e ações realizadas, incluindo a abertura e a saída do App, junto com o identificador de instalação
> - Nome da reação que você fixa ou desafixa, junto com o identificador de instalação
> - Nome do autor, da reação ou do episódio que você abre, e do episódio que você ouve ou termina de ouvir, junto com o identificador de instalação
> - Que você favoritou sons ou adicionou sons a uma pasta, e quantos, mas nunca quais sons nem o nome da pasta (exceto na Pesquisa de Pastas, se você participar)

E acrescente ao final:

> Você pode desligar o envio das métricas de uso e dos termos buscados em Configurações > Privacidade, na opção "Enviar dados de uso".

Depois de "Métricas de uso", acrescente:

> Termos buscados (a partir da versão 14.1):
> - O texto da busca, em minúsculas e sem acentos
> - Onde você buscou (vírgulas ou episódios)
> - Se a busca encontrou algum resultado
> - Data e hora da busca
> - Identificador de instalação
>
> Usamos o identificador para entender a sequência de ações em uma visita ao App (por exemplo: abriu, buscou, tocou, compartilhou). Cerca de 24 horas depois, apagamos esse registro e guardamos apenas quantas vezes cada termo foi buscado em cada dia, sem identificador e sem horário. Textos longos ou que parecem conter e-mail, link, telefone ou CPF são descartados no seu dispositivo e não são enviados. Mesmo assim, evite digitar dados pessoais na busca.

Depois de "Estatísticas de compartilhamento", acrescente (o App já envia estes dados, mas a política ainda não diz):

> Estatísticas de reprodução:
> - Identificador e tipo do conteúdo reproduzido (som ou música)
> - Data e hora da reprodução
> - Se a reprodução foi automática
> - Identificador de instalação e versão do App
>
> Você pode desligar o envio das estatísticas de compartilhamento e de reprodução em Configurações > Privacidade > Tendências.

Em "Sinal periódico de atividade", acrescente:

> - A partir da versão 14.1, o sinal também informa se a opção "Enviar dados de uso" está ligada ou desligada. Assim sabemos quantas pessoas a desligaram. O sinal vai junto com o identificador de instalação e é enviado nos dois casos.

## 2.6 Dados que NÃO coletamos

Remova "O conteúdo das suas buscas".

## 2.7 Analytics e Monitoramento

Acrescente ao final:

> A partir da versão 14.1, desligar "Enviar dados de uso" em Configurações > Privacidade também desliga o Firebase Analytics. Os relatórios de falhas (Firebase Crashlytics) continuam sendo enviados, porque são necessários para corrigir problemas do App.

## 4. Como Usamos as Informações

Acrescente à lista de usos:

> - Saber o que as pessoas procuram e não encontram, para decidir quais conteúdos adicionar
> - Entender a sequência de ações em visitas recentes ao App, por identificador de instalação, sem saber quem é a pessoa

Na lista "NÃO usamos dados para", troque "Criação de perfis individuais de comportamento" por:

> - Criação de perfis de interesses, opiniões ou preferências de cada pessoa

## 8. Retenção de Dados

Troque "Dados no servidor: Retidos indefinidamente de forma agregada." por (os registros guardam o identificador, então "agregada" não descreve o que acontece hoje):

> - Dados no servidor: Retidos por tempo indeterminado, ligados apenas ao identificador de instalação, exceto os termos buscados.

E acrescente:

> - Termos buscados: Ficam ligados ao identificador de instalação por cerca de 24 horas. Depois, guardamos somente o total de buscas de cada termo por dia, por tempo indeterminado. Como esses totais não têm ligação com nenhuma instalação, não é possível localizar ou excluir neles as buscas de uma pessoa específica.

## 11. Suas Escolhas

Acrescente:

> - Dados de uso: Você pode desligar o envio de métricas de uso, termos buscados e dados do Firebase Analytics em Configurações > Privacidade, na opção "Enviar dados de uso". Os relatórios de falhas e o sinal periódico de atividade, que informa se essa opção está ligada, continuam sendo enviados.

## App Store Connect

Em Privacidade do App, declare **Histórico de Busca** (Search History), com finalidade de Análise (Analytics), **vinculado** ao usuário (vai junto com um identificador que não muda) e **não** usado para rastreamento. Confira se Dados de Uso e Identificadores estão declarados do mesmo jeito.
