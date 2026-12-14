# Yama Doğrulayıcı

Windows Server'ların **o ayın güncellemesini gerçekten alıp almadığını** tek komutla kontrol eden, salt okunur bir PowerShell betiği (Windows PowerShell 5.1 ve PowerShell 7).

Patch Tuesday'den sonra "WSUS onayladı, kurulmuştur" demek yetmiyor. Bazı sunucular yeniden başlatılmamış, bazıları güncellemeyi hiç almamış oluyor, IIS gibi rollerin plan dışı güncellemeleri de ayrıca takip edilmek zorunda. Bu betik tüm sunuculara bakıp bir Excel raporu çıkarıyor. Sorunlu sunucular raporun en üstünde, onların içinde de domain controller'lar önde listeleniyor.

## Ne kontrol ediliyor?

| Kontrol | Nereden |
|---|---|
| Build ve UBR (ör. `14393.9782`) | `HKLM\...\Windows NT\CurrentVersion` |
| Kurulu KB'ler | `Get-HotFix` |
| Domain controller mı? | `Win32_ComputerSystem.DomainRole` |
| IIS kurulu mu? | `W3SVC` servisi |
| Bekleyen yeniden başlatma | CBS / Windows Update kayıt defteri anahtarları |

Her sunucu şu durumlardan birini alır:

- **UYUMLU**: Baseline'daki UBR'ye ulaşılmış ya da KB kurulu.
- **EKSIK**: Aylık güncelleme ya da (IIS varsa) IIS güncellemesi yok.
- **YENIDEN_BASLAT**: Güncelleme kurulu ama sunucu yeniden başlatılmamış. Bu durumda güncelleme henüz koruma sağlamaz.
- **BASELINE_YOK**: O sürüm için baseline'a değer girilmemiş.
- **ERISILEMEDI**: WinRM ile bağlanılamadı.

> Betik hiçbir şey kurmaz ve hiçbir ayarı değiştirmez, yalnızca okur.

## Örnek sonuç (lab, Windows Server 2019 DC)

Güncelleme öncesi:

```
Build           : 17763.9245
DC              : True
Durum           : EKSIK
Aciklama        : Aylık güncelleme yok (mevcut UBR 9245; beklenen: UBR >= 9623 veya KB5134640 / KB5143582).
```

Aralık güncellemesi kurulup sunucu yeniden başlatıldıktan sonra:

```
Build           : 17763.9625
DC              : True
Durum           : UYUMLU
```

## Gereksinimler

- Windows PowerShell 5.1 (Windows Server 2016 ve sonrasında hazır gelir) veya PowerShell 7
- Hedef sunucularda WinRM (etki alanında varsayılan olarak açıktır)
- Sunucu listesini AD'den almak için RSAT ActiveDirectory modülü (ya da `-ComputerName` parametresi)
- İsteğe bağlı: [ImportExcel](https://github.com/dfinke/ImportExcel) modülü. Varsa renkli .xlsx üretilir, yoksa Türkçe Excel'de doğru açılan bir CSV.

## Kullanım

### En kolay yol: `Calistir.bat`

Repoyu **Code → Download ZIP** ile indirip açın ve `Calistir.bat` dosyasına çift tıklayın. Dosya şunları yapar:

1. Yönetici değilseniz yönetici olarak yeniden açılır (UAC sorusu gelir).
2. Klasördeki dosyaların "internetten indirildi" işaretini kaldırır.
3. Betiği **yalnızca o oturum için** `-ExecutionPolicy Bypass` ile çalıştırır. Sunucunun kalıcı execution policy ayarı değişmez.
4. Sunucu adlarını sorar. Boş bırakırsanız AD'deki tüm etkin sunucuları tarar.
5. Bitince `rapor` klasörünü açar.

Klasörde `baseline.json` adlı bir dosya varsa onu kullanır, yoksa `ornekler\baseline-ornek.json`'u.

Execution policy Group Policy ile `AllSigned` ya da `Restricted` olarak zorlanmışsa bat dosyası bunu aşmaya çalışmaz, uyarı verip durur. O durumda betiğin kurum sertifikasıyla imzalanması gerekir.

### PowerShell'den

İnternetten indirilen zip'teki betikler Windows tarafından engellenir. İlk seferde klasörde bir kez şunu çalıştırın:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

```powershell
# AD'deki tüm etkin sunucular
.\Invoke-PatchAudit.ps1 -BaselinePath .\ornekler\baseline-ornek.json

# Yalnızca bir OU
.\Invoke-PatchAudit.ps1 -BaselinePath .\baseline.json -SearchBase "OU=Sunucular,DC=ornek,DC=local"

# Elle verilen liste ve farklı kimlik bilgisi
.\Invoke-PatchAudit.ps1 -BaselinePath .\baseline.json -ComputerName SRV01,SRV02 -Credential (Get-Credential)
```

Rapor `.\rapor\` klasörüne yazılır.

## Baseline dosyası

Her ay için küçük bir JSON dosyası hazırlanır. Örnek dosya: `ornekler/baseline-ornek.json` (Aralık 2026).

```json
{
  "Name": "2026-12",
  "Builds": {
    "17763": { "MinimumUBR": 9623, "IisMinimumUBR": 9625, "RequiredKBs": ["KB5134640", "KB5143582"] }
  },
  "IisRequiredKBs": {
    "17763": ["KB5143582"]
  }
}
```

- **MinimumUBR**: O ayın kümülatif güncellemesinin build sonu. Kümülatif güncellemeler sonraki ay yenisiyle değiştirildiği için eski KB, `Get-HotFix` listesinden düşebilir. Bu yüzden asıl güvenilir kontrol UBR'dir.
- **IisMinimumUBR**: IIS için plan dışı bir güncelleme varsa onun build sonu. Yalnızca IIS kurulu sunucularda aranır.
- **RequiredKBs**: UBR'yi bilmiyorsanız ya da ek kontrol istiyorsanız. Biri kuruluysa yeterli sayılır.
- **IisRequiredKBs**: Yalnızca IIS kurulu sunucularda aranır.

Değerleri her ay Microsoft'un "Windows Server update history" sayfalarından doğrulayın. Bilmediğiniz alanı `null` bırakın.

## Testler

```powershell
Invoke-Pester .\tests
```

Değerlendirme mantığı (`Get-PatchStatus`) ağa bağlanmadan, sahte verilerle test edilir.

## Lisans

MIT
