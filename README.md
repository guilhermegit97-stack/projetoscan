# T200 para iPhone

Versão experimental em SwiftUI para iOS 16 ou posterior. Importa CSV separado por ponto e vírgula e consulta um ELM327 Bluetooth LE compatível com os serviços FFF0 ou FFE0. A conexão depende das características do adaptador. Use com o veículo estacionado e mantenha o app aberto. Toque em Parar e salvar antes de sair. A leitura usa a primeira resposta de cada consulta e não apaga falhas.

## Compilação

Envie os arquivos da raiz, incluindo .github/workflows/t200.yml, para a branch main. O GitHub Actions executa Gerar T200 quando o código ou o workflow muda. Também é possível usar Run workflow. Confira a cota de macOS antes de enviar. A execução bem-sucedida disponibiliza T200-XR por três dias. Extraia o ZIP para obter T200.ipa. A instalação exige assinatura para o dispositivo.

Para compilar localmente no Mac, abra T200.xcodeproj no Xcode, escolha a equipe de assinatura e um identificador de pacote disponível e execute no iPhone. Mantenha credenciais e registros de viagens fora do repositório.
