// Dados da página de andamento. É o único arquivo que muda no dia a dia.
// Situação das tarefas (s): "feito", "fazendo" ou "falta".
// Situação dos equipamentos (s): "comprar", "confirmar", "caminho" (já comprado), "tem" ou "depois".
// Meta: tabela e simulador aceitam "sim", "parte" ou "nao". carro: true só depois de medir no veículo.
window.ANDAMENTO = {
  atualizado: "2026-12-31",
  manchete: "O FMC150 leu a Hilux. No Renegade, o motor ainda não aparece pela tomada OBD.",
  resumo: "Estamos criando a nossa própria biblioteca para ler os dados dos veículos da frota, sem depender da lista de cada fabricante de rastreador.",

  caminho: [
    { t: "Ler no carro", d: "Uma placa escuta a rede da Hilux.", s: "falta" },
    { t: "Testar na bancada", d: "O simulador finge ser o carro.", s: "fazendo" },
    { t: "Embarcar", d: "A biblioteca vai para o rastreador.", s: "falta" },
    { t: "Ver no painel", d: "O dado chega certo na central.", s: "falta" }
  ],

  frentes: [
    { nome: "Compras", proximo: "Comprar em janeiro a placa de 2 canais e as peças pequenas", tarefas: [
      { t: "Lista de compras revisada", s: "feito" },
      { t: "Lista ajustada para caber atrás do tablet", s: "feito" },
      { t: "Raspberry, tablet e rastreadores na mão", s: "feito" },
      { t: "Placa CANable comprada, a caminho", s: "fazendo" },
      { t: "Placa CAN de 2 canais", s: "falta" },
      { t: "Cabo OBD com pontas soltas, para ler o carro", s: "falta" },
      { t: "Entrada USB-C e borne", s: "falta" },
      { t: "Resistores, chaves, fusível e dissipador", s: "falta" } ] },
    { nome: "Simulador", proximo: "Gravar o cartão do Raspberry", tarefas: [
      { t: "Programa que finge ser carro e caminhão", s: "feito" },
      { t: "Tela de controle para o tablet", s: "feito" },
      { t: "Escolha entre 5 carros da frota", s: "feito" },
      { t: "Resultado do que o rastreador pegou", s: "feito" },
      { t: "Leitor do carro no tablet, com dados brutos", s: "feito" },
      { t: "Instalar no Raspberry", s: "falta" },
      { t: "Montar as ligações", s: "falta" },
      { t: "Conferir com a placa CANable", s: "falta" },
      { t: "Testar o leitor na Hilux", s: "falta" },
      { t: "Caixa impressa em 3D", s: "falta" } ] },
    { nome: "Bibliotecas", proximo: "Confirmar os 9 dados da Hilux no carro", tarefas: [
      { t: "Tabelas de todos os veículos num formato só", s: "feito" },
      { t: "Contas conferidas com leituras de carros parecidos", s: "feito" },
      { t: "Hilux: tabela de teste dos 9 dados", s: "feito" },
      { t: "Hilux: confirmar os 9 dados da meta", s: "falta" },
      { t: "Hilux: achar o combustível na rede", s: "falta" },
      { t: "Hilux: cintos do passageiro e de trás", s: "falta" },
      { t: "Pesados: modelo, ano e conector", s: "falta" } ] },
    { nome: "Testes", proximo: "Testar o FMC003 no Renegade e voltar o FMC150 para a Hilux", tarefas: [
      { t: "Roteiro da bancada", s: "feito" },
      { t: "Roteiro da Hilux", s: "feito" },
      { t: "Lista do que falta para o primeiro teste", s: "feito" },
      { t: "Programa de captura ensaiado sem a placa", s: "feito" },
      { t: "FMC003 enviando dados da Hilux", s: "feito" },
      { t: "FMC003: hodômetro igual ao do painel do carro", s: "feito" },
      { t: "FMC150 lendo a rede da Hilux, direto na tomada OBD", s: "feito" },
      { t: "FMC150: acelerador lido de 0 a 100%", s: "feito" },
      { t: "FMC150: hodômetro certo com o arquivo próprio da Hilux", s: "feito" },
      { t: "FMC150: porta do motorista, setas e pisca-alerta", s: "feito" },
      { t: "Marcha calculada por rotação e velocidade: tirar a dúvida entre 3ª e 5ª", s: "fazendo" },
      { t: "Renegade: trajeto, velocidade por GPS e tensão da bateria chegando", s: "feito" },
      { t: "Renegade: primeira viagem gravada, cerca de 68 km", s: "feito" },
      { t: "Renegade: arquivo certo no FMC150, mas sem dados do motor. Descobrir o motivo", s: "fazendo" },
      { t: "Renegade: comparar com o FMC003", s: "falta" },
      { t: "Achar 4x4, ré, ar-condicionado e limpador", s: "falta" },
      { t: "Hilux: portas do carona e de trás esquerda", s: "falta" },
      { t: "Conferir combustível e rotação com o painel do carro", s: "falta" },
      { t: "Preparar a placa CANable", s: "falta" },
      { t: "FMC003 de fábrica no simulador", s: "falta" },
      { t: "FMC150 no simulador", s: "falta" },
      { t: "Primeira escuta da rede da Hilux", s: "falta" } ] },
    { nome: "Embarque e painel", proximo: "Retomar os dados brutos por volta de 05/01, com a proposta já pronta", tarefas: [
      { t: "Módulos pesquisados", s: "feito" },
      { t: "Ver o que o painel já recebe", s: "feito" },
      { t: "FMC150 enviando para a nossa plataforma, ao lado do FMC003", s: "feito" },
      { t: "Marca principal definida: Teltonika. Maxtrack talvez como secundária", s: "feito" },
      { t: "Preparar o painel para os dados brutos", s: "fazendo" },
      { t: "Comparação dos rastreadores Teltonika, em PDF", s: "feito" },
      { t: "Escolher o módulo", s: "falta" },
      { t: "Embarcar e rodar uma semana na Hilux", s: "falta" } ] }
  ],

  metaTexto: "São os 9 dados que um rastreador de mercado já lê na Hilux. Quando a última coluna estiver cheia, a nossa biblioteca empata com a dele. Ela só marca o que a nossa própria escuta confirmar. O que os rastreadores já leram na Hilux está escrito embaixo de cada dado. Além dos 9, o FMC150 leu acelerador, freio de mão, setas e pisca-alerta. O ar-condicionado não aparece. Limpador, 4x4 e ré não apareceram com o primeiro arquivo e falta testar com o próprio da Hilux.",
  meta: [
    { d: "Velocidade", obs: "O FMC003 e o FMC150 leram.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Rotação", obs: "O FMC003 e o FMC150 leram.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Hodômetro", obs: "O FMC003 e o FMC150 batem com o painel do carro.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Motor ligado", obs: "Já chega pelo FMC003.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Pedal do freio", obs: "O FMC150 leu certo.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Portas", obs: "O FMC150 leu a do motorista e a de trás direita. Não lê a de trás esquerda. Falta a do carona.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Faróis", obs: "O FMC150 leu certo o baixo e o alto.", tabela: "sim", simulador: "sim", carro: false },
    { d: "Combustível", obs: "O FMC003 e o FMC150 mostram o mesmo valor. Falta achar na rede.", tabela: "parte", simulador: "sim", carro: false },
    { d: "Cintos", obs: "O FMC150 leu só o do motorista. Na tabela faltam os de trás.", tabela: "parte", simulador: "parte", carro: false }
  ],

  // gravado: visto em carro real do mesmo modelo ou de modelo irmão; padrao: norma pública; confirmar: candidato
  veiculos: [
    { nome: "Toyota Hilux", foto: "hilux", gravado: 30, padrao: 3, confirmar: 21, nota: "Primeiro da fila." },
    { nome: "Ford Ranger", foto: "ranger", gravado: 20, padrao: 0, confirmar: 9, nota: "Hodômetro, combustível e pneus já vistos em outras Ranger." },
    { nome: "Renault Kwid elétrico", foto: "kwid", gravado: 1, padrao: 0, confirmar: 23, nota: "Dados do Dacia Spring, o irmão europeu (na foto)." },
    { nome: "Scania", foto: "scania", gravado: 0, padrao: 16, confirmar: 7, nota: "Confirmar se a saída FMS está ativa." },
    { nome: "Renault Oroch", foto: "oroch", gravado: 7, padrao: 0, confirmar: 13, nota: "Dados do Duster e do Sandero." },
    { nome: "Liebherr", foto: "liebherr", gravado: 0, padrao: 16, confirmar: 0, nota: "Falta saber o modelo." },
    { nome: "Caterpillar", foto: "cat", gravado: 0, padrao: 16, confirmar: 0, nota: "Falta saber o modelo." },
    { nome: "Sany", desenho: "caminhao", gravado: 0, padrao: 16, confirmar: 0, nota: "Falta saber o modelo." },
    { nome: "Jeep Renegade", foto: "renegade", gravado: 12, padrao: 0, confirmar: 3, nota: "Faltam hodômetro e combustível." }
  ],

  // Lista completa de peças. preco: em reais, sem impostos nem frete; só nas que faltam comprar.
  equipamentos: [
    { nome: "Placa Waveshare 2-CH CAN FD HAT", desenho: "hat", s: "comprar", q: "1 un.", d: "Chip MCP2518FD. Finge ser o carro e o caminhão.", preco: 329.99, link: "https://pt.aliexpress.com/item/1005005315735215.html" },
    { nome: "Cabo OBD macho com pontas soltas", desenho: "cabo", s: "comprar", q: "1 un.", d: "Usar só os pinos 5, 6 e 14 e isolar os outros, principalmente o 16.", preco: 24.39, link: "https://pt.aliexpress.com/item/1005013695658170.html" },
    { nome: "Plaquinha USB-C fêmea", desenho: "usbc", s: "comprar", q: "1 un.", d: "Com 5,1 kΩ em CC1 e CC2. Entrada de energia.", preco: 7.69, link: "https://pt.aliexpress.com/item/1005004848153846.html" },
    { nome: "Borne plugável", desenho: "borne", s: "comprar", q: "1 pacote", d: "3,81 mm, 8 pinos, ângulo reto.", preco: 12.90, link: "https://pt.aliexpress.com/item/1005005511990041.html" },
    { nome: "Placa perfurada", desenho: "perfurada", s: "comprar", q: "1 un.", d: "5 x 7 cm, para soldar o borne.", preco: 7.99, link: "https://pt.aliexpress.com/item/1005010103507745.html" },
    { nome: "Resistor de 120 Ω", desenho: "resistor", s: "comprar", q: "1 pacote", d: "1/4 W. A bancada usa 2.", preco: 11.59, link: "https://pt.aliexpress.com/item/1005013012043485.html" },
    { nome: "Chave liga/desliga KCD11", desenho: "chave", s: "comprar", q: "1 pacote", d: "10 x 15 mm, 2 pinos. A caixa usa 2.", preco: 8.20, link: "https://pt.aliexpress.com/item/1005008660260508.html" },
    { nome: "Dissipador para Raspberry Pi 4", desenho: "dissipador", s: "comprar", q: "1 jogo", d: "Alumínio, 5 e 6 mm de altura, sem ventoinha.", preco: 13.09, link: "https://pt.aliexpress.com/item/1005003083830470.html" },
    { nome: "Fusível de vidro de 1 A", desenho: "fusivel", s: "comprar", q: "1 pacote", d: "5 x 20 mm. Só serve se o porta-fusível for de vidro.", preco: 8.99, link: "https://pt.aliexpress.com/item/1005007849985028.html" },
    { nome: "Multímetro", foto: "multimetro", s: "tem", d: "Regula o conversor em 13,8 V." },
    { nome: "Placa CANable 2.0 Pro S", desenho: "usbcan", s: "caminho", d: "Escuta a rede do carro e confere o simulador.", link: "https://pt.aliexpress.com/item/1005007909055219.html" },
    { nome: "Raspberry Pi 4", foto: "pi", s: "tem", d: "O cérebro do simulador." },
    { nome: "Cartão microSD de 32 GB", desenho: "cartao", s: "tem", d: "Já está no Raspberry." },
    { nome: "Tablet LG de 10 polegadas", foto: "tablet", s: "tem", d: "A tela de controle." },
    { nome: "Rastreador FMC003", desenho: "obdplug", s: "tem", d: "Já roda na Hilux e envia ao painel.", link: "https://www.teltonika-gps.com/products/trackers/obd-data/fmc003" },
    { nome: "Rastreador FMC150", desenho: "rastreador", s: "tem", d: "Leu a Hilux em 30/12. No Renegade, ainda sem dados do motor.", link: "https://teltonika-gps.com/products/trackers/FMC150" },
    { nome: "Rastreador FMC650", desenho: "rastreador", s: "tem", d: "Aceita os nossos próprios códigos.", link: "https://wiki.teltonika-gps.com/view/FMC650_Manual_CAN_IO" },
    { nome: "Leitor por indução ECAN02", desenho: "inducao", s: "tem", d: "Lê a rede por fora do fio. Falta localizar.", link: "https://wiki.teltonika-gps.com/view/ECAN02" },
    { nome: "Tomada OBD", desenho: "obd", s: "tem", d: "Igual à do carro. Conferir se é fêmea." },
    { nome: "Cabo OBD em Y", desenho: "caboy", s: "tem", d: "Divide a tomada OBD em duas." },
    { nome: "Conversor step-up", foto: "conversor", s: "tem", d: "Sobe para 13,8 V e alimenta o rastreador." },
    { nome: "Porta-fusível", desenho: "portafusivel", s: "tem", d: "Conferir se é de vidro ou de lâmina." },
    { nome: "Cabo USB", desenho: "cabousb", s: "tem", d: "Leva a energia até a caixa." },
    { nome: "ESP32", foto: "esp", s: "tem", d: "Opcional: botões de verdade, se um dia quiser." },
    { nome: "Módulo para a nossa biblioteca", desenho: "rastreador", s: "depois", d: "Só depois de escolher o modelo." },
    { nome: "Conector J1939 de 9 pinos", desenho: "j1939", s: "depois", d: "Só para testar caminhão na bancada." }
  ],
  comprasNota: "Compra prevista para janeiro, no AliExpress. Com impostos e sem frete, a estimativa é de R$ 539 em dois pedidos (a placa sozinha e as peças pequenas juntas) ou R$ 614 em um só. Preços vistos em 30/12: conferir no carrinho.",

  ganhos: [
    { t: "Manutenção pelo km real", d: "O hodômetro chega sozinho e o aviso sai na hora certa.", usa: "Hodômetro" },
    { t: "Combustível conferido com a nota", d: "O que entrou no tanque comparado com o que foi pago.", usa: "Combustível" },
    { t: "Alerta de motorista em risco", d: "Cinto solto, porta aberta ou freio de mão puxado, andando.", usa: "Cintos, portas e velocidade" },
    { t: "Aviso antes da quebra", d: "Temperatura, pressão do óleo e filtro do diesel com alarme.", usa: "Dados do motor" },
    { t: "Bateria desligada", d: "Descobrir quando alguém corta a energia do carro.", usa: "Km desde a bateria desligada" },
    { t: "Liberdade para trocar de módulo", d: "A biblioteca é nossa e funciona em marcas diferentes.", usa: "Biblioteca confirmada" }
  ],

  espera: [
    "Modelo da câmera que leu o 4x4 e em que fios ela estava ligada",
    "Esquema de ligação do Renegade, pedido ao vendedor da Teltonika",
    "Se o porta-fusível é de vidro ou de lâmina",
    "Marca e modelo do tablet, para desenhar a caixa",
    "Tamanho máximo da impressora 3D",
    "Modelo do caminhão Sany, da Liebherr e da Caterpillar"
  ],

  creditos: [
    { nome: "Toyota Hilux", autor: "Chanokchon", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:2021_Toyota_Hilux_Revo_Prerunner_Double-Cab_2.4_Mid.jpg" },
    { nome: "Ford Ranger", autor: "玄史生", licenca: "CC0", pagina: "https://commons.wikimedia.org/wiki/File:2019_Ford_Ranger_Wildtrak_T6_(cropped).jpg" },
    { nome: "Dacia Spring", autor: "Alexander Migl", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:2023_Dacia_Spring_1X7A6282.jpg" },
    { nome: "Scania", autor: "Alf van Beem", licenca: "domínio público", pagina: "https://commons.wikimedia.org/wiki/File:Scania_truck_R_450,_FreshLinc.JPG" },
    { nome: "Renault Oroch", autor: "RL GNZLZ", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:Renault_Duster_Oroch_Intens_2020.jpg" },
    { nome: "Liebherr", autor: "Christoph893", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:Liebherr_R956.jpg" },
    { nome: "Caterpillar", autor: "Alf van Beem", licenca: "CC0", pagina: "https://commons.wikimedia.org/wiki/File:Caterpillar_320D_p1.JPG" },
    { nome: "Jeep Renegade", autor: "Throwawayacc222", licenca: "CC0", pagina: "https://commons.wikimedia.org/wiki/File:2019_Jeep_Renegade_Trailhawk_white.jpg" },
    { nome: "Raspberry Pi 4", autor: "Laserlicht", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:Raspberry_Pi_4_Model_B_-_Top.jpg" },
    { nome: "Tablet", autor: "Julien Houbrechts", licenca: "CC BY-SA 2.0", pagina: "https://commons.wikimedia.org/wiki/File:Samsung_Galaxy_Tab_10.1.jpg" },
    { nome: "Fonte", autor: "SparkFun Electronics", licenca: "CC BY 2.0", pagina: "https://commons.wikimedia.org/wiki/File:Mean_Well_Switching_Power_Supply_-_12VDC,_12.5A.jpg" },
    { nome: "Conversor", autor: "Retired electrician", licenca: "CC0", pagina: "https://commons.wikimedia.org/wiki/File:XL4015-based_CC-CV_buck_converter_modules_02.jpg" },
    { nome: "Multímetro", autor: "Cjp24", licenca: "CC BY-SA 3.0", pagina: "https://commons.wikimedia.org/wiki/File:Digital_multimeter.jpg" },
    { nome: "ESP32", autor: "VectorVoyager", licenca: "CC BY-SA 4.0", pagina: "https://commons.wikimedia.org/wiki/File:ESP32-S3_on_paper.jpg" }
  ]
};
