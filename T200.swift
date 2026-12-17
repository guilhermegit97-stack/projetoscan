import SwiftUI
import Charts
import CoreBluetooth
import UniformTypeIdentifiers

@main struct T200App: App {
    var body: some Scene { WindowGroup { Home().preferredColorScheme(.dark) } }
}
struct Signal: Identifiable {
    let id, title, unit: String
    init(_ id: String,_ title: String,_ unit: String) { self.id=id; self.title=title; self.unit=unit }
}
let signals = [Signal("rpm","Rotação","rpm"),Signal("km_h","Velocidade","km/h"),Signal("motor_C","Motor","°C"),Signal("ECU_V","Central","V"),Signal("STFT_pct","Correção curta","%"),Signal("LTFT_pct","Correção longa","%"),Signal("admissao_C","Ar admitido","°C"),Signal("pedal_pct","Pedal","%"),Signal("borboleta_pct","Borboleta","%"),Signal("lambda_B1S1","Lambda","λ"),Signal("lambda_alvo","Lambda alvo","λ"),Signal("trilho_kPa","Trilho A","kPa"),Signal("turbo_alvo_abs_kPa","Turbo alvo","kPa"),Signal("turbo_real_abs_kPa","Turbo medido","kPa"),Signal("trilhoB_kPa","Trilho B","kPa"),Signal("MAP_abs_kPa","Coletor","kPa"),Signal("intercooler2_C","CACT 2","°C"),Signal("escape_kg_h","Escape","kg/h")]
struct Sample: Identifiable {
    let id:Int
    let t,y:Double
}
struct Raw: Identifiable {
    let id:UUID
    let label:String
    let device:CBPeripheral
}
final class Reader: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var status="Escolha um CSV ou procure seu ELM327 BLE."
    @Published var devices=[Raw]()
    @Published var active=false
    @Published var values=[String:[Sample]]()
    @Published var notices=[String]()
    @Published var saved:URL?
    private var central:CBCentralManager?
    private var current:CBPeripheral?
    private var writer:CBCharacteristic?
    private var buffer="", command=""
    private var plan=[String]()
    private var started=Date()
    private var timer:Timer?
    private var count=0, cycle=0, misses=0, valid=0, high=0
    private var handle:FileHandle?
    private let requests=["010C","010D","0105","0106","0107","010F","0142","0149","0111","0134","0144","0101"]
    private let services=[CBUUID(string:"FFF0"),CBUUID(string:"FFE0")]
    private let stamp=ISO8601DateFormatter()
    private func reset() {
        count=0;cycle=0;valid=0;misses=0;high=0;values=[:];notices=[];saved=nil
    }
    func load(_ url:URL) {
        guard !active else{return}
        let granted=url.startAccessingSecurityScopedResource()
        defer {if granted {url.stopAccessingSecurityScopedResource()}}
        do {
            if (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)>20000000 {status="Use um CSV de até 20 MB.";return}
            let text=try String(contentsOf:url,encoding:.utf8)
            let lines=text.split(whereSeparator:{$0.isNewline})
            guard let head=lines.first else {status="Arquivo vazio.";return}
            let cols=head.replacingOccurrences(of:"\u{FEFF}",with:"").components(separatedBy:";")
            guard let ti=cols.firstIndex(of:"segundos"),let ok=cols.firstIndex(of:"estado"),let pi=cols.firstIndex(of:"pid") else {status="Escolha leituras.csv da V8, V9 ou V10.";return}
            let pairs=signals.compactMap{ s -> (Int,String)? in
                guard let i=cols.firstIndex(of:s.id) else{return nil};return (i,s.id)
            }
            reset()
            var samples=[String:[Sample]]()
            var low=0,n=0,events=0,seq=0,prev = -100.0,pairCount=0
            let target=cols.firstIndex(of:"turbo_alvo_abs_kPa"),actual=cols.firstIndex(of:"turbo_real_abs_kPa")
            let ctl=cols.firstIndex(of:"controle_turbo")
            for line in lines.dropFirst() {
                let row=line.split(separator:";",omittingEmptySubsequences:false)
                guard row.count==cols.count,row[ok]=="OK",let t=Double(row[ti]),t.isFinite else {continue}
                for (i,key) in pairs where !row[i].isEmpty {
                    guard let y=Double(row[i]),y.isFinite else{continue}
                    count+=1;samples[key,default:[]].append(Sample(id:count,t:t,y:y))
                    if key=="STFT_pct" {n+=1;if y <= -20 {low+=1}}
                }
                if row[pi]=="0170",let ai=target,let bi=actual,let a=Double(row[ai]),let b=Double(row[bi]) {
                    pairCount+=1
                    if t-prev>2.6 {seq=0}
                    let bad=ctl.map{row[$0]=="3"} ?? false
                    seq = !bad && a>=180 && a-b>=50 ? seq+1 : 0
                    if seq==3 {events+=1}
                    prev=t
                }
            }
            values=samples
            notices=["Arquivo • "+url.lastPathComponent,"STFT ≤ −20% em \(low) de \(n) leituras.",pairCount>0 ? "Trechos de desvio do turbo pelo filtro local: \(events)." : "Sem pares de turbo para análise."]
            status="Arquivo local • \(count) valores interpretados"
        } catch {status=error.localizedDescription}
    }
    func scan(){
        guard !active else{return}
        devices=[]
        if let c=central {centralManagerDidUpdateState(c)}
        else{central=CBCentralManager(delegate:self,queue:.main)}
    }
    func centralManagerDidUpdateState(_ c:CBCentralManager){
        guard c.state == .poweredOn else{stop("Confira a permissão e o Bluetooth do iPhone.");return}
        if !active {
            status="Buscando adaptadores BLE próximos por 12 s…"
            c.scanForPeripherals(withServices:nil)
            DispatchQueue.main.asyncAfter(deadline:.now()+12){[weak self] in
                guard let s=self,!s.active else{return}
                s.central?.stopScan()
                s.status=s.devices.isEmpty ? "Nenhum nome BLE encontrado. Verifique o tipo de adaptador." : "Selecione somente seu adaptador OBD."
            }
        }
    }
    func centralManager(_ c:CBCentralManager,didDiscover p:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber){
        guard !active,let name=(advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name,!name.isEmpty,!devices.contains(where:{$0.id==p.identifier}) else{return}
        devices.append(Raw(id:p.identifier,label:name,device:p))
    }
    func connect(_ p:CBPeripheral){
        guard !active else{return}
        central?.stopScan();reset();active=true;current=p;p.delegate=self
        status="Verificando serviço BLE…";central?.connect(p);arm(18)
    }
    func centralManager(_ c:CBCentralManager,didConnect p:CBPeripheral){if p==current {p.discoverServices(services)}}
    func centralManager(_ c:CBCentralManager,didFailToConnect p:CBPeripheral,error:Error?){if current==p {stop("Falha na conexão BLE.")}}
    func centralManager(_ c:CBCentralManager,didDisconnectPeripheral p:CBPeripheral,error:Error?){if current==p {stop("Conexão encerrada.")}}
    func peripheral(_ p:CBPeripheral,didDiscoverServices error:Error?){
        guard p==current else{return}
        guard let s=p.services?.first(where:{services.contains($0.uuid)}) else{stop("Perfil BLE não suportado. Use a ponte do PC.");return}
        p.discoverCharacteristics(nil,for:s)
    }
    func peripheral(_ p:CBPeripheral,didDiscoverCharacteristicsFor s:CBService,error:Error?){
        guard p==current else{return}
        let dual=s.uuid==services[0]
        guard let rx=s.characteristics?.first(where:{$0.uuid==CBUUID(string:dual ? "FFF1":"FFE1")}),
              let tx=s.characteristics?.first(where:{$0.uuid==CBUUID(string:dual ? "FFF2":"FFE1")}),
              rx.properties.contains(.notify) || rx.properties.contains(.indicate),
              tx.properties.contains(.write) || tx.properties.contains(.writeWithoutResponse)
        else {stop("Serviço sem canal serial compatível.");return}
        writer=tx;p.setNotifyValue(true,for:rx)
    }
    func peripheral(_ p:CBPeripheral,didUpdateNotificationStateFor ch:CBCharacteristic,error:Error?){
        guard current==p else{return}
        guard ch.isNotifying else{stop("Sem notificações BLE.");return}
        plan=["ATI","ATE0","ATL0","ATS0","ATH0","ATSP0","0100"]
        started=Date();stamp.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        send()
    }
    private func arm(_ delay:Double){
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:delay,repeats:false){[weak self] _ in self?.stop("Sem resposta. Verifique a ignição e o adaptador.")}
    }
    private func send(){
        guard let p=current,let ch=writer,active else{return}
        if plan.isEmpty {plan=requests;cycle+=1}
        command=plan.removeFirst();buffer=""
        let kind:CBCharacteristicWriteType=ch.properties.contains(.write) ? .withResponse : .withoutResponse
        if kind == .withoutResponse && !p.canSendWriteWithoutResponse {stop("BLE ocupado. Reconecte.");return}
        p.writeValue(Data((command+"\r").utf8),for:ch,type:kind)
        arm(command=="0100" ? 30:8)
    }
    func peripheral(_ p:CBPeripheral,didUpdateValueFor ch:CBCharacteristic,error:Error?){
        guard current==p,let bytes=ch.value else{return}
        buffer+=String(decoding:bytes,as:UTF8.self)
        guard buffer.count<8192 else{stop("Resposta extensa demais.");return}
        guard buffer.contains(">") else{return}
        timer?.invalidate()
        let answer=buffer.uppercased().replacingOccurrences(of:" ",with:"").replacingOccurrences(of:">",with:"")
        if command.hasPrefix("AT"){
            if command=="ATI" {
                guard ["ELM","OBD","STN","VLINK"].contains(where:{answer.contains($0)}) else{stop("Identificação ELM não reconhecida.");return}
            } else if !answer.contains("OK"){stop("Adaptador recusou "+command);return}
        } else if command=="0100" {
            guard answer.contains("4100") else{stop("Sem resposta do veículo.");return}
            do {
                let file=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("T200-"+String(UUID().uuidString.prefix(8))+".csv")
                let header="hora;segundos;pid;estado;hex;"+signals.map{$0.id}.joined(separator:";")+"\r\n"
                try Data(header.utf8).write(to:file);handle=try FileHandle(forWritingTo:file);try handle?.seekToEnd();saved=file
                started=Date()
            }catch{stop("Não foi possível criar o CSV.");return}
        } else {
            consume(answer)
            if misses>=12 {stop("12 consultas sem leitura. CSV preservado.");return}
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.1){[weak self] in self?.send()}
    }
    private func consume(_ answer:String){
        let prefix="41"+String(command.suffix(2))
        let lines=answer.split(whereSeparator:{$0.isNewline}).map(String.init).filter{$0.hasPrefix(prefix)}
        let t=Date().timeIntervalSince(started)
        var key="",x=0.0
        let hex=lines.first ?? ""
        if hex.count>=6,let a=UInt8(hex.dropFirst(4).prefix(2),radix:16) {
            let b=UInt8(hex.dropFirst(6).prefix(2),radix:16)
            let w=Double(a)*256+Double(b ?? 0)
            switch command {
            case "010C" where b != nil:key="rpm";x=w/4
            case "010D":key="km_h";x=Double(a)
            case "0105":key="motor_C";x=Double(a)-40
            case "010F":key="admissao_C";x=Double(a)-40
            case "0106","0107":key=command=="0106" ? "STFT_pct":"LTFT_pct";x=(Double(a)-128)/1.28
            case "0142" where b != nil:key="ECU_V";x=w/1000
            case "0149","0111":key=command=="0149" ? "pedal_pct":"borboleta_pct";x=Double(a)*100/255
            case "0134" where b != nil:key="lambda_B1S1";x=w/32768
            case "0144" where b != nil:key="lambda_alvo";x=w/32768
            case "0101":
                let msg="Luz da injeção "+((a & 128)>0 ? "solicitada":"não solicitada")+" • \(a & 127) código(s) na primeira resposta"
                if notices.first != msg {notices.insert(msg,at:0)}
            default:break
            }
        }
        let ok = !key.isEmpty || (command=="0101" && hex.count>=6)
        misses=ok ? 0:misses+1
        if !key.isEmpty {
            count+=1;values[key,default:[]].append(Sample(id:count,t:t,y:x))
            if (values[key]?.count ?? 0)>500 {values[key]?.removeFirst()}
            if key=="STFT_pct" {
                high=abs(x)>=15 ? high+1:0
                if high==3 {notices.append("Aos \(Int(t)) s • 3 correções de magnitude ≥15%. Confira o CSV.")}
            }
        }
        status="BLE • \(Int(t)) s • \(count) valores • primeira resposta"
        let base:[String] = [stamp.string(from:Date()),String(t),command,ok ? "OK":"sem dado",hex]
        let fields = base + signals.map { $0.id == key ? String(x) : "" }
        do {try handle?.write(contentsOf:Data((fields.joined(separator:";")+"\r\n").utf8))}catch{stop("Erro ao salvar arquivo.")}
    }
    func stop(_ message:String){
        timer?.invalidate();active=false;writer=nil
        let old=current;current=nil
        if let p=old {central?.cancelPeripheralConnection(p)}
        try? handle?.close();handle=nil
        status=message
    }
}
struct Home: View {
    @StateObject private var r=Reader()
    @State private var importing=false
    @State private var picked:Raw?
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("FASTBACK   /   TURBO 200     •     FLEX").font(.caption.bold()).foregroundStyle(.mint)
                    Text(r.status).font(.headline)
                    if r.active {
                        Button("Parar e salvar"){r.stop("Leitura encerrada.")}.tint(.orange).buttonStyle(.borderedProminent)
                    } else {
                        HStack {
                            Button("Abrir CSV"){importing=true}.buttonStyle(.borderedProminent)
                            Button("Procurar BLE"){r.scan()}.buttonStyle(.bordered)
                        }
                        ForEach(r.devices){d in
                            Button(d.label+"  •  "+String(d.id.uuidString.prefix(5))){picked=d}
                        }
                        if let u=r.saved {ShareLink(item:u){Label("Compartilhar CSV",systemImage:"square.and.arrow.up")}}
                    }
                    ForEach(Array(r.notices.suffix(5).enumerated()),id:\.offset){entry in
                        Text(entry.element).font(.subheadline).padding(10).frame(maxWidth:.infinity,alignment:.leading).background(.teal.opacity(0.17),in:RoundedRectangle(cornerRadius:12))
                    }
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12){
                        ForEach(signals){s in
                            if let a=r.values[s.id],let last=a.last {
                                VStack(alignment:.leading,spacing:5){
                                    Text(s.title).font(.caption).foregroundStyle(.secondary)
                                    Text(last.y.formatted(.number.precision(.fractionLength(0...3)))).font(.title2.monospacedDigit().bold()).minimumScaleFactor(0.55).lineLimit(1)
                                    Text(s.unit).font(.caption2)
                                    Chart(Array(a.suffix(60))){p in
                                        LineMark(x:.value("Segundo",p.t),y:.value(s.title,p.y)).foregroundStyle(.mint)
                                    }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height:56)
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(13).background(Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:18))
                            }
                        }
                    }
                    Text("Somente leitura • Use estacionado ou como passageiro. Aplicativo independente. Dados BLE da primeira resposta por consulta. Gráficos das últimas 60 amostras. Os filtros não identificam uma peça defeituosa.").font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }.background(Color(red:0.035,green:0.083,blue:0.13)).navigationTitle("T200")
        }.tint(.mint)
        .fileImporter(isPresented:$importing,allowedContentTypes:[.commaSeparatedText,.plainText,.data]){selection in
            if case .success(let u)=selection {r.load(u)}
        }
        .alert(item:$picked){ d in
            Alert(title:Text("Conectar a "+d.label+"?"),message:Text("Confirme que este é seu ELM327. Estacione ao ar livre em P, com freio de estacionamento e ignição ligada. Mantenha o app em primeiro plano."),primaryButton:.default(Text("Iniciar")){r.connect(d.device)},secondaryButton:.cancel())
        }
        .onChange(of:phase){next in if next == .background && r.active {r.stop("Sessão encerrada ao sair do aplicativo.")}}
    }
}
