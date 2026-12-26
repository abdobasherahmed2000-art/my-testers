import Foundation

/**
 * The app's items and their UPA supply numbers, the same table as Android's UpaMap.kt. Other numbers and new items are learnt from UPA
 * itself (UpaDesk.learn); he links or changes any of them from «ربط الأصناف».
 */
public enum UpaMap {
    /** key = UPA numbers (+ between them) × UPA units in one app unit. */
    private static let NAFAQA = #"""
3208|أنسولين فيال = 40000748+g6221508165914 × 1
3470|سيدوفاج = 40000941 × 10
3105|شوجارلوبلس = 40001936 × 10
2903|بروباميثون = 40000449 × 1
4691|كابوزايد = 40000271 × 10
2786|كونكور = 40000207 × 10
5077|كونكور-أملو = 150021960 × 10
867|إيزابريل كو = 40000579 × 10
6429|شارتوريج بلس = 150108658 × 14
3143|إزماتك 7 قرص = 40000599 × 7
3143|إزماتك 10 قرص = 40000599 × 10
4489|أورسوفالك = 40002629 × 10
4878|كلوبيدوجريل = 40001695 × 10
4986|بيتولفكس = 150009132 × 1
4552|ألبيومين = 150107799 × 1
4605|كلكسان 40 = 40001457 × 1
7051|كليكسان Enoxaparin = 150127310 × 1
7051|كليكسان Exapine = 150020478 × 1
4738|كال برج = 150008315 × 10
5098|يوثركس 100 = 40000873 × 25
5100|يوثركس 50 = 40000874 × 25
3549|رانديل = 40001028 × 10
|T4 Thyro 100 برطمان = 150007577 × 100
3515|أنسولين خرطوش = 40000985 × 1
x|ملح ٩٪ ٥٠٠ مل = 150004905 × 1
x|ملح ٩٪ ٢٥٠ مل = 150021563 × 1
x|جلوكوز ٥٪ = 150021554 × 1
x|رينجر = 150006530 × 1
x|بروفلجان = 40001093 × 1
x|فلاجيل = 150000585 × 1
x|أتروبين = 40001565 × 1
x|ماركين = 40000237 × 1
x|أفدرين = 150010369 × 1
x|ليدوكايين = 40001746 × 1
x|ديكساميثازون = 40000491 × 1
x|دانست = 150000710 × 1
x|بروبوفول = 40001179 × 1
x|سبازمو = 40001348 × 1
x|ديبوتركس = 40000540 × 1
x|كيتولاك = 150000762 × 1
x|أدرينالين = 40000024 × 1
x|نيوستجمين ٢٥ = 40001023 × 1
x|نيوستجمين ٥٠ = 40001022 × 1
x|أتراكيم ٢٥ = 40000163 × 1
x|أتراكيم ٥٠ = 150004548 × 1
x|أيزوفلوران = 40000818 × 1
x|سيفترياكسون ١ جم = 40000350 × 1
x|بيتادين ١٠٪ = 40001150 × 1
x|ثيوبنتال = 150000794 × 1
x|ميدازولام = 150009092 × 1
x|زيلون ١ جم = 40000307 × 1
x|أنتوديم ٢٠ = 40000621 × 1
"""#

    private static let KIDNEY = #"""
x|دانست = 150000710 × 1
x|سيفاكسون = 40000350 × 1
x|أولفنة = 40000519 × 1
x|ديكادرون = 40000491 × 1
x|ضد الحساسية = 40000390 × 1
x|أنتوديد = 40000621 × 1
793|إثروبيوتين = 40000595+150021100+150170145 × 1
4738|كال برج = 150008315 × 10
5171|ميثيل تكنو = 150007309 × 1
885|بون كير = 40000031 × 10
x|هيبارين = 40000733 × 1
5289|حديد أمبول = 150007590+150021447 × 1
x|محلول ملح ٩٪ = 40002220 × 1
2786|كونكور = 40000207 × 10
x|سبازمو = 40001348 × 1
x|سيناكالسيت = 40000401 × 10
"""#

    public static let links: [UpaLink] = read(.NAFAQA, NAFAQA) + read(.KIDNEY, KIDNEY)

    /** Product = supply item, read live on 25/12: one item has two numbers or more, and all of them are read as the supply item's. */
    public static let supply: [String: String] = pairs(#"""
150110664=150108658
150031151=150004905
150039170=40001565
150040838=150009092
150047849=40001310
150052250=150000585
150052609=40000491
150107430=150000794
150107521=150000762
150109175=40000350
150109170=40000350
150129711=40000733
150130097=40000519
150032229=40002220
150031674=40000390
150032250=40000621
150109219=40000163
150124473=40001023
150109859=40001023
150129006=40001093
150133470=40001150
150047930=150021447
150053508=150021100
150051602=40000941
150121328=40001695
150031890=40000401
150034383=40000207
150041002=150007309
150066348=40000031
150041466=40000491
150046069=40001348
150109380=40000540
150115747=40000818
150030848=40001746
150038203=150000585
150065876=150021563
150108580=150107799
"""#)

    /** The supply items' names as UPA has them. */
    public static let names: [String: String] = pairs(#"""
40000024=T29 / Adrenaline 1mg/ml - Ampoule (1ml) (I.V./I.M./S.C.) - [Adrenamax (Chemipharm) - Adrenaline (Egypharma) - Epinephrine (Misr)] (UPA 24/25)
40000031=T31 / Alfacalcidol 1mcg - Capsule - [Bone Care] (UPA 24/25)
40000163=T25 / Atracurium 25mg - Ampoule (2.5ml) - [Atrabesylate] (UPA 24/25)
40000207=T29 / Bisoprolol 5mg - Tablet - [Egypro - Caprol - Bisolock] (UPA 24/25)
40000237=T25 / Bupivacaine 0.5% Heavy - Ampoule (4ml) - [Sunnypivacaine (Spinal)] (UPA 24/25)
40000271=T29 / Captopril 50mg + Hydrochlorothiazide 25mg - Tablet - [Angiopress Comp 50/25 - Farcopril Plus 50/25 - Prilocapt Plus 50/25] (UPA 24/25)
40000307=T26 / Cefazolin 1G - Vial + Solvent - [Zinol] (UPA 24/25)
40000350=T26 / Ceftriaxone 1G (I.V.) - Vial + Solvent - [Ceftriaxone (EVA Pharma) - Epicephin (EIPICO) - Kempoxone (Ramepharma) - Rameceftrax (Rameda)] (UPA 24/25)
40000390=T17 / Chlorpheniramine 5mg - Ampoule (1ml) - [Pirafene] (UPA 23/24)
40000401=T31 / Cinacalcet 30mg - Tablet - [Cinacalcet (Multicare) - Paracalcet (Global Napi)] (UPA 24/25)
40000449=T21 / Betamethasone + Clotrimazole + Gentamicin - Cream - Tube (15G) - [Propamethone] (UPA 24/25)
40000491=T31 / Dexamethasone 8mg/2ml - Ampoule (2ml) - [Dexamethasone (INAD) - Dexamethasone (Amriya) - Dexamethasone (DGP) - Dexamethasone (Egypharma) - Dexanocorten (Pharo) - Jectacortin (Hilma) - Dexamethasone (EIPICO) - Dexamethasone (SEDICO)] (UPA 24/25)
40000519=T25 / Diclofenac Na 75mg - Ampoule (3ml) - [Declophen - Diclofenac Sodium (DGP) - Epifenac - Inflagesic - Rheumarene - Zacaglone] (UPA 24/25)
40000540=T29 / Dobutamine 250mg/20ml - Ampoule (20ml) - [Dobutamine (Hameln)] (UPA 24/25)
40000579=T29 / Enalapril 20mg + Hydrochlorothiazide 12.5mg - Tablet - [Ezapril Co 20/12.5] (UPA 24/25)
40000595=T31 / Erythropoietin 4,000 IU - Vial - [Epoetin] (UPA 24/25)
40000599=T30 / Esomeprazole 40mg - Cap/Tab - [Esmatac - Esmoproton - Esogerdazole - Neximash - Orgixium - Stomopral] (UPA 24/25)
40000621=T30 / Famotidine 20mg - Ampoule - [Antodine] (UPA 24/25)
40000733=T29 / Heparin Sodium 5000 IU - Ampoule (1ml) - [(Allmed Middle East - CID - Nile)] (UPA 24/25)
40000748=T31 / Insulin Human Mix 70/30 (70% Human Insulin Isophan Protamine + 30% Soluble Human Insulin) - Vial (10ml) - [Insulinagypt (MUP) - Insulin H Mix (SEDICO) - Human Insulin (Vacsera)] (UPA 24/25)
40000818=T25 / Isoflurane - Bottle (100ml) - [Isoflurane (Sunny Pharmaceutical) - Isomodern (Aman) - Isoflurane (ACDIMA) - Isoflurane (UP Pharma)] (UPA 24/25)
40000873=T31 / Levothyroxine 100mcg - Tablet - [Euthyrox] (UPA 24/25)
40000874=T31 / Levothyroxine 50mcg - Tablet - [Euthyrox] (UPA 24/25)
40000941=T31 / Metformin 850mg - Tablet - [Cidophage - Mepaphage SR] (UPA 24/25)
40000985=Insulin Human Mix 70/30 (70% Human Insulin Isophan Protamine + 30% Soluble Human Insulin) - Cartridge (3ml) - [Mixtard Penfill]
40001022=T25 / Neostigmine 0.5mg/1ml - Ampoule (1ml) - [Epistigmin 0.5mg/ml] (UPA 24/25)
40001023=T25 / Neostigmine 2.5mg/1ml - Vial (5ml) - [Epistigmin 2.5mg/ml] (UPA 24/25)
40001028=T29 / Nicorandil 20mg - Tablet - [Randil] (UPA 24/25)
40001093=T25 / Paracetamol 1G/100ml - Vial/Bag (100ml) - [Grandcemol - Medalgesic - Paracpimol - Pentamol - Rotapyretic - Paracetamol (Sunny Pharmaceutical) - Paracetamol (Rameda)] (UPA 24/25)
40001150=Povidone Iodine 10% Antiseptic Solution - Bottle (1L ) With Dispenser - [Betadine]
40001179=T25 / Propofol 1% - Ampoule (20ml) - [Propofol 1% MCT] (UPA 24/25)
40001310=T25 / Suxamethonium Chloride 100mg/5ml - Ampoule (5ml) - [Succinyl Choline] (UPA 24/25)
40001348=T30 / Tiemonium 5mg/2ml - Ampoule - [Spasmofree (Adwia) - Tiemonium (Egypharma) - Tiemonium (EVA) - Visceralgine (SEDICO)] (UPA 24/25)
40001457=T29 / Enoxaparin 40mg/0.4ml - Prefilled Syringe - [Clexane 4000IU] (UPA 24/25)
40001565=T29 / Atropine 1mg/ml - Ampoule (1ml) - [Atropine (Biocapital) - Atropine (Misr) - Atropine (Memphis) - Atropine (Nile)] (UPA 24/25)
40001627=T29 / Heparin Calcium 5000 IU - Ampoule - [Cal Heparine 5000 IU] (UPA 24/25)
40001695=T29 / Clopidogrel 75mg - Tablet - [Angosmooth - Borgavix - Clatex - Contrastrok - Itolavix] (UPA 24/25)
40001746=T25 / Lidocaine 2% (50ml) - Vial (50ml) - [Debocaine (DBK) - Lidocaine (Alexandria)] (UPA 24/25)
40001936=T31 / Vildagliptin 50mg + Metformin 850mg - Tablet - [Futavildix - Gliptus Plus - Icandra Plus - Sugarlo Plus - Vanvilda Plus] (UPA 24/25)
40002220=T32 / Sodium Chloride 0.9% (Normal Saline) Infusion - Bottle (500ml) (ROM) - [Al Mottahedon - Allmed Middle East - Ateco - Nasr - Nile - Otsuka Ateco] (UPA 24/25)
40002629=T30 / Ursodeoxycholic Acid 250mg - Capsule - [Ursofalk] (UPA 24/25)
150000585=T26 / Metronidazole 500mg - Vial/Bag (100ml) - [Cidogyl (CID) - Flazol (Nile) - Metronidazole (Sunny Pharmaceutical) - Metronidazole (Rotabiogen) - Trichogyl (Nasr) - Metronidazole (Otsuka)] (UPA 24/25)
150000710=T30 / Ondansetron 4mg/2ml - Ampoule - [Danasetron - Danset - Ondametic - Ragitovak - Rotadansetron - Vomifraton] (UPA 24/25)
150000762=T25 / Ketorolac 30mg - Ampoule (2ml) - [Adolor (Pharco) - Ketolac (Amriya) - Ketorolac (Sunny Pharmaceutical)] (UPA 24/25)
150000794=T25 / Thiopental Sodium 500mg - Vial - [Thiopental (UP Pharma) - Thiopental (EIPICO)] (UPA 24/25)
150004548=T25 / Atracurium 50mg - Ampoule (5ml) - [Atracurium (Hameln) Benzyl Alcohol Free] (UPA 24/25)
150004905=T32 / Sodium Chloride 0.9% (Normal Saline) Infusion - Bottle (500ml) with Rubber Cap (عبوة اورام) - [Otsuka Egypt] (UPA 24/25)
150006530=T32 / Ringer Infusion - Bottle (500ml) with Rubber Cap (عبوة اورام) - [Otsuka Egypt] (UPA 24/25)
150007309=Vitamin B12 (Methylcobalamin) 1000mcg - Orodispersible Film - [Methyltechno]
150007577=T31 / Levothyroxine 100mcg - Tablet - [T4 Thyro - Thyroxine] (UPA 24/25)
150007590=Iron Sucrose 100mg/5ml - Ampoule - [Ampofer]
150008315=Calcium Carbonate 1600mg - Eq. to Elemental Calcium 640mg - Tablet - [Cal Preg]
150009092=T28 / Midazolam 5mg/ml - Ampoule (1ml) - [Midathetic (Amoun) - Midazolam (Hamlen)] (UPA 24/25)
150009132=Cyanocobalamin (Vitamin B12) - Ampoule - [Betolvex]
150010369=T25 / Ephedrine 25mg - Ampoule (1ml) - [Ephedrine (Misr)] (UPA 24/25)
150020478=T29 / Enoxaparin 40mg/0.4ml - Prefilled Syringe - [Exapine 4000IU] (UPA 24/25)
150021100=T31 / Erythropoietin 4,000 IU - Vial (1ml) - [Epiao - Gerepo] (UPA 24/25)
150021447=Iron Sucrose 100mg/5ml - Ampoule (5ml) - [Itoferrose]
150021554=T9 / Glucose 5% Infusion - Bottle (500ml) with Rubber Cap - [Allmed Middle East - Otsuka Egypt for Otsuka Gypto - Otsuka Gypto] (UPA 21/22)
150021563=T32 / Sodium Chloride 0.9% (Normal Saline) Infusion - Bottle (250ml) (ROM) - [Al Mottahedon] (UPA 24/25)
150021960=T29 / Amlodipine 5mg + Bisoprolol 5mg  - Tablet - [Concor Amlo] (UPA 24/25)
150107799=Human Albumin 20% - Vial (50ml) - [Human Albumin 20% (Grifols)]
150108658=T29 / Telmisartan 40mg + Hydrochlorothiazide 12.5mg - Tablet - [Chartoreg 40/12.50] (UPA 24/25)
150127310=T29 / Enoxaparin 40mg/0.4ml - Prefilled Syringe (0.4ml) - [Enoxaparin (Nanjing/Polygon Pharma) 4000IU] (UPA 24/25)
150170145=SO / Recombinant Erythropoietin Alfa 4,000 IU
"""#)

    private static func pairs(_ table: String) -> [String: String] {
        Dictionary(table.components(separatedBy: "\n").map { ($0.cut("="), $0.past("=")) }, uniquingKeysWith: { _, b in b })
    }
    private static func read(_ c: Custody, _ table: String) -> [UpaLink] {
        table.components(separatedBy: "\n").map { l in UpaLink(c, l.cut(" = "), l.past(" = ").cut(" × ").components(separatedBy: "+"), Int(l.past(" × "))!) }
    }
}
