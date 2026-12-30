--!strict
-- Police : infractions mineures.
-- Une infraction est signalée par une source (excès de vitesse détecté ici ; plus tard Pee, drogue… via
-- vise.exports.call("police.infraction", "pee")). Si un policier est assez proche pour la voir, il
-- intervient : vous devez vous arrêter (en voiture), il vient jusqu'à vous, écrit, puis la liste native
-- « Pay the fine / Refuse » s'ouvre. Refuser : une étoile.
-- Script VISE (Luau). GPL-3.0-or-later.

local ListMenu = require("list_menu_helpers")
local Textes = require("textes_menu")
local Limites = require("limites_route")
-- Textes prêtés au menu natif (le jeu les montre rarement ; Animations les emploie dans ses sous-menus).
ListMenu.LABEL_POOL = { "INTERACT_GIVE", "INTERACT_HELP" }

local function log(m: string)
    vise.log("police: " .. m)
end

local function appel(nom: string, sig: string, ...: any): (boolean, ...any)
    return pcall(vise.native.call, nom, sig, ...)
end

-- Réglages --------------------------------------------------------------------------------------
local AUCUN = string.rep("\0", 16)
local GROUPE_POLICE = 0xA49E591C -- groupe de relations « COP »
local CARNET = 0x34609DAC -- scénario « Write Notebook »
local PORTEFEUILLE = 0x96F2DE61 -- PATHSET_PLAYER_CURRENCY
local BANQUE = 0x545AA73A -- PATHSET_PLAYER_CURRENCY_BANK
local DISTANCE_ARRET = 2.0 -- m (à pied)
local DISTANCE_VOITURE = 1.3 -- m (vous au volant : il vient à la vitre)
local DUREE_ECRITURE = 3.5 -- s de carnet avant la liste
local PIETON_MAX = 25.0 -- m : vous au volant, un policier à pied plus loin n'intervient pas
local RAYON_TEMOIN = 50.0 -- m : seulement pour choisir quel policier vient (le jeu décide s'il a vu)
local VALIDITE = 3.0 -- s : le jeu a ce délai pour signaler que la police vous voit
local POURSUITE_VITESSE = 40.0 -- m/s max de la patrouille qui vous suit
local POURSUITE_STYLE = 1074528293 -- style de conduite « pressé » (feux et trafic contournés)
local POURSUITE_ECART = 8 -- m : distance qu'elle garde derrière vous
local DISTANCE_GARE = 60.0 -- m : vous arrêté et elle à moins de ça, elle vient se garer derrière vous
local RECUL_GARE = 7.0 -- m derrière le centre de votre voiture, dans son axe

-- Fouille du coffre avant l'amende (le contenu vient du mod Coffres).
local CHANCE_FOUILLE = 0.5
local DUREE_FOUILLE = 5.0 -- s penché dans le coffre
local RECUL_COFFRE = 3.0 -- m derrière le centre de la voiture
local PENCHE = 0x1AADBD34 -- scénario « Inspect Engine » du jeu : penché dans une voiture
local PORTE_COFFRE = 5

-- Les infractions connues : amende et nom (journal).
type Infraction = { amende: number, nom: string, titre: string, vu: string }
local INFRACTIONS: { [string]: Infraction } = {
    vitesse = { amende = 150, nom = "speeding", titre = "Speeding", vu = "speeding" },
    pee = { amende = 100, nom = "public urination", titre = "Public urination", vu = "urinating in public" },
    drogue = { amende = 250, nom = "drug use", titre = "Drug use in public", vu = "using drugs in public" },
    degats = { amende = 120, nom = "damaged vehicle", titre = "Driving a damaged vehicle",
        vu = "driving a damaged vehicle" },
}
-- 22/12 : la limite est celle du jeu (lib/limites_route.luau) ; avant, une estimation donnait 30 presque partout.
local TOLERANCE_MPH = 10 -- au-delà de limite + tolérance pendant DUREE_EXCES s : infraction
local DUREE_EXCES = 2.0 -- s au-dessus du seuil avant que ce soit une infraction
local CARROSSERIE_MIN = 0.75 -- état de carrosserie (1 = neuve) sous lequel la voiture est « endommagée »
local MOTEUR_MIN = 0.70 -- état du moteur (1 = neuf), idem
local DUREE_AFFICHAGE = 8.0 -- s d'affichage de l'encadré d'aide

-- Outils ----------------------------------------------------------------------------------------
local function joueur(): string?
    local ok, ped = appel("PLAYER::PLAYER_PED_ID", "->h")
    if ok and type(ped) == "string" and ped ~= AUCUN then
        return ped
    end
    return nil
end

local function position(e: string): (number?, number?, number?)
    local ok, x, y, z = appel("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
    if ok and type(x) == "number" then
        return x, y, z
    end
    return nil, nil, nil
end

-- Point à `recul` m derrière le centre d'un véhicule, dans son axe.
local function derriere(v: string, recul: number): (number?, number?, number?)
    local x, y, z = position(v)
    local _, cap = appel("ENTITY::GET_ENTITY_HEADING", "h->f32", v)
    if x == nil or y == nil or z == nil or type(cap) ~= "number" then
        return nil, nil, nil
    end
    local r = cap -- le jeu donne déjà des radians
    return x + math.sin(r) * recul, y - math.cos(r) * recul, z
end

local function distance(a: string, b: string): number
    local x0, y0, z0 = position(a)
    local x1, y1, z1 = position(b)
    if x0 == nil or x1 == nil or y0 == nil or y1 == nil or z0 == nil or z1 == nil then
        return math.huge
    end
    return math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2 + (z1 - z0) ^ 2)
end

local function en_voiture(p: string): boolean
    local ok, v = appel("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p, false, false, false)
    return ok and v == true
end

local function vehicule(p: string): string?
    local ok, v = appel("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", p, false)
    if ok and type(v) == "string" and v ~= AUCUN then
        return v
    end
    return nil
end

local function vitesse_mph(e: string): number
    local _, ms = appel("ENTITY::GET_ENTITY_SPEED", "h->f32", e)
    return if type(ms) == "number" then ms * 2.236936 else 0
end

local limite_mph = 0 -- 0 = inconnue : pas d'excès de vitesse possible
local limite_age = 0.0
local route_vue = ""
local function lire_limite(v: string, x: number, y: number, z: number, ecoule: number)
    local l, source = Limites.lire(v, x, y, z)
    if l ~= nil then
        limite_mph, limite_age = l, 0
    else
        limite_age += ecoule
        if limite_age > 5 then -- coupure brève (carrefour, parking) : on garde la dernière
            limite_mph = 0
        end
    end
    local cle = tostring(l) .. source
    if cle ~= route_vue then
        route_vue = cle
        log(string.format("route : limite %s (%s)", if l ~= nil then l .. " mph" else "inconnue", source))
    end
end
-- Pour Speed on Minimap : la limite et la vitesse à partir de laquelle c'est une infraction (0 = inconnue).
vise.exports.provide("police.limite", function(): (number, number)
    return limite_mph, limite_mph + TOLERANCE_MPH
end)

local function vitesse_kmh(e: string): number
    local _, ms = appel("ENTITY::GET_ENTITY_SPEED", "h->f32", e)
    return if type(ms) == "number" then ms * 3.6 else 0
end

local function est_policier(p: string): boolean
    local _, g = appel("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", p)
    return g == GROUPE_POLICE
end

local function lire(sortie: buffer, ped: string): string?
    local e = buffer.readstring(sortie, 0, 16)
    if e ~= AUCUN and e ~= ped then
        return e
    end
    return nil
end

local function existe(h: string): boolean
    local _, e = appel("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
    return e == true
end

-- Liste du jeu « autour du joueur » (personnages ou véhicules). Le jeu range la liste dans un tableau à
-- lui et en donne l'adresse ; vise.memory.read la lit sans risque (relevé du 16/12 : en-tête de 8 octets,
-- nombre à +8, capacité à +12, puis des poignées de 16 octets lues de 16 en 16 à partir de +8 ; seules
-- les poignées que le jeu reconnaît sont gardées).
local function autour(nom: string, sig: string, ped: string, ...: any): { string }
    local res: { string } = {}
    local sortie = buffer.create(16)
    local ok = appel(nom, sig, ped, sortie, ...)
    if not ok then
        return res
    end
    local adresse = buffer.readu32(sortie, 0) + buffer.readu32(sortie, 4) * 0x100000000
    if adresse == 0 then
        return res
    end
    local tete = vise.memory.read(adresse, 16)
    if tete == nil then
        return res
    end
    local capacite = math.clamp(buffer.readu32(tete, 12), 0, 128)
    local contenu = vise.memory.read(adresse, 8 + 16 * (capacite + 1))
    if contenu == nil then
        return res
    end
    local i = 8
    while i + 16 <= buffer.len(contenu) do
        local h = buffer.readstring(contenu, i, 16)
        if h ~= AUCUN and h ~= ped and existe(h) then
            table.insert(res, h)
        end
        i += 16
    end
    return res
end

-- Le policier ciblé en focus, sinon le plus proche dans le rayon : à pied, ou au volant / passager
-- d'une voiture (listes « personnages » et « véhicules » autour du joueur).
-- Le policier vous voit-il ? Tout près (il vous entend), oui. Sinon il faut que vous soyez dans son
-- champ de vision (devant lui) ET que rien ne soit entre vous (rayon de visée du jeu).
local DISTANCE_ENTENDU = 6.0 -- m
local DEMI_CHAMP = 70.0 -- degrés de part et d'autre de son regard (140° en tout)
local function voit(flic: string, ped: string): (boolean, string)
    local fx, fy, fz = position(flic)
    local px, py, pz = position(ped)
    if fx == nil or fy == nil or fz == nil or px == nil or py == nil or pz == nil then
        return false, "position inconnue"
    end
    local dx, dy = px - fx, py - fy
    local d = math.sqrt(dx * dx + dy * dy + (pz - fz) ^ 2)
    if d <= DISTANCE_ENTENDU then
        return true, "tout près"
    end
    local _, cap = appel("ENTITY::GET_ENTITY_HEADING", "h->f32", flic)
    if type(cap) == "number" then
        local r = cap -- radians
        local cosinus = (-math.sin(r) * dx + math.cos(r) * dy) / math.max(math.sqrt(dx * dx + dy * dy), 0.01)
        if cosinus < math.cos(math.rad(DEMI_CHAMP)) then
            return false, "vous tourne le dos"
        end
    end
    local okl, degage = appel("ENTITY::HAS_ENTITY_CLEAR_LOS_TO_ENTITY", "h,h,b,b->b", flic, ped, true, true)
    if okl and degage == false then
        return false, "un obstacle le cache"
    end
    return true, "vous voit"
end

local function trouver_policier(ped: string, rayon: number): (string?, string)
    -- Vous au volant : un policier à pied ne compte que s'il est tout près (il ne court pas après une
    -- voiture) ; sinon ce sont les policiers en voiture qui interviennent.
    local au_volant = en_voiture(ped)
    local function possible(p: string, d: number): boolean
        return not au_volant or d <= PIETON_MAX or en_voiture(p)
    end
    local s = buffer.create(16)
    local ok, t = appel("PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY", "i32,buf,b,b->b", 0, s, false, false)
    if ok and t == true then
        local e = lire(s, ped)
        if e ~= nil and est_policier(e) and distance(ped, e) <= rayon and possible(e, distance(ped, e)) and voit(e, ped) then
            return e, "ciblé en focus"
        end
    end
    local meilleur: string? = nil
    local dmin = rayon
    local refus: { [string]: number } = {}
    local function candidat(p: string)
        if est_policier(p) then
            local d = distance(ped, p)
            local vu, pourquoi = false, ""
            if d < dmin and possible(p, d) then
                vu, pourquoi = voit(p, ped)
                if not vu then
                    refus[pourquoi] = (refus[pourquoi] or 0) + 1
                end
            end
            if vu then
                meilleur, dmin = p, d
            end
        end
    end
    for _, p in autour("PED::GET_PED_NEARBY_PEDS", "h,buf,i32->", ped, -1) do
        candidat(p)
    end
    for _, v in autour("PED::GET_PED_NEARBY_VEHICLES", "h,buf->", ped) do
        local _, cond = appel("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", v, -1)
        if type(cond) == "string" and cond ~= AUCUN and cond ~= ped and existe(cond) then
            candidat(cond)
        end
    end
    local m = meilleur
    if m == nil and next(refus) ~= nil then
        local t: { string } = {}
        for pourquoi, n in refus do
            table.insert(t, string.format("%d %s", n, pourquoi))
        end
        log("policiers proches mais aveugles : " .. table.concat(t, ", "))
    end
    if m ~= nil then
        return m, string.format("%s, %.0f m", if en_voiture(m) then "en voiture" else "à pied", dmin)
    end
    return nil, ""
end

-- Protection contre l'étoile du jeu pendant la scène (et 10 s après) ------------------------------
local protection = 0.0
local function proteger(ped: string, actif: boolean)
    appel("PLAYER::SET_POLICE_IGNORE_PLAYER", "h,b->", ped, actif)
end

-- La scène ----------------------------------------------------------------------------------------
type Etat = "attend_arret" | "se_gare" | "descend" | "marche" | "va_coffre" | "fouille" | "ecrit" | "choix"
type Scene = {
    flic: string, etat: Etat, chrono: number, relance: number, d_avant: number,
    infraction: string, detail: string?, voiture: string?,
    patrouille: string?, tire: boolean?,
}
local scene: Scene? = nil
local degats_signales: string? = nil -- voiture déjà verbalisée pour dégâts (jusqu'à réparation)
local en_attente: { quoi: string, age: number, detail: string? }? = nil -- infraction pas encore vue par un policier

-- Le policier et sa voiture restent chargés pendant la scène (sinon le jeu les fait disparaître dès
-- qu'ils sont loin), puis sont rendus au jeu.
local function garder(e: string?)
    if e ~= nil then
        appel("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", e, true, true)
    end
end

local function rendre(e: string?)
    if e ~= nil and existe(e) then
        appel("ENTITY::SET_ENTITY_AS_NO_LONGER_NEEDED", "buf->", buffer.fromstring(e))
    end
end

-- Gyrophare et sirène de la patrouille.
local function alarme(v: string?, actif: boolean, discret: boolean?)
    if v == nil then
        return
    end
    if actif then
        appel("VEHICLE::SET_VEHICLE_HAS_MUTED_SIRENS", "h,b->", v, false)
    end
    appel("VEHICLE::_SET_VEHICLE_AI_CAN_USE_SIREN", "h,b->", v, actif)
    appel("VEHICLE::SET_VEHICLE_SIREN", "h,b->", v, actif)
    -- Mode « gyrophare + sirène » (4) du contrôleur de sirène du jeu, celui des feux spéciaux.
    appel("VEHICLE::_SET_EMERGENCY_VEHICLE_SIREN_STATE", "h,i32,i32,i32->", v, 4, if actif then 1 else 0, 1)
    appel("VEHICLE::_SET_VEHICLE_SPECIAL_LIGHTS", "h,b->", v, actif)
    if actif then
        appel("AUDIO::BLIP_SIREN", "h->", v) -- coup de sirène, comme une interpellation
    end
    if discret then
        return
    end
    local _, feux = appel("VEHICLE::IS_VEHICLE_SIREN_ON", "h->b", v)
    local _, son = appel("VEHICLE::IS_VEHICLE_SIREN_AUDIO_ON", "h->b", v)
    log(string.format("sirène %s : gyrophare=%s, son=%s", if actif then "allumée" else "éteinte", tostring(feux), tostring(son)))
end

local function relacher(s: Scene)
    alarme(s.patrouille, false)
    appel("TASK::CLEAR_PED_TASKS", "h,b->", s.flic, false)
    rendre(s.patrouille)
    rendre(s.flic)
    protection = 10.0
    log("policier relâché")
end

local function etoiles(ped: string, n: number, pourquoi: string)
    protection = 0
    proteger(ped, false)
    appel("PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32->", ped, n)
    log(string.format("%d étoile(s) : %s", n, pourquoi))
end

-- Réplique orale du policier : à faire (les répliques vocales du jeu ne sortent pas encore ; en cours
-- d'étude). Pour l'instant, seulement notée au journal.
local function policier_dit(phrase: string)
    log("réplique prévue : " .. phrase)
end

-- Armes dans le coffre : nil si la voiture n'en a pas, s'il est illisible ou si Coffres est désactivé.
local function armes_du_coffre(v: string): (number?, string?)
    local ok, n, nom = pcall(vise.exports.call, "coffres.armes", v)
    if ok and type(n) == "number" then
        return n, nom
    end
    return nil, nil
end

local function aide(texte: string)
    pcall(vise.gameui.notice, "tip", texte, "", nil, DUREE_AFFICHAGE)
end

-- Il vient à vous ; en voiture, une fois sur deux, il fouille d'abord le coffre.
local function venir(s: Scene)
    s.etat, s.chrono, s.relance, s.d_avant = "marche", 0, 0.3, math.huge
    if s.voiture == nil or s.tire then
        return
    end
    s.tire = true
    local n = armes_du_coffre(s.voiture)
    if n == nil then
        log("coffre illisible ou absent : pas de fouille")
    elseif math.random() >= CHANCE_FOUILLE then
        log("il ne fouille pas le coffre")
    else
        s.etat, s.relance = "va_coffre", 0
        aide("The officer wants to search your trunk. Stay in your vehicle.")
        log("il va fouiller le coffre")
    end
end

local function vrai_mort(p: string): boolean
    local ok, m = appel("ENTITY::IS_ENTITY_DEAD", "h->b", p)
    return ok and m == true
end
local function blesse_par(p: string, ped: string): boolean
    local ok, m = appel("ENTITY::HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", "h,h,b,b->b", p, ped, true, true)
    return ok and m == true
end

local function fermer_coffre(s: Scene)
    if s.voiture ~= nil and existe(s.voiture) then
        appel("VEHICLE::SET_VEHICLE_DOOR_SHUT", "h,i32,b->", s.voiture, PORTE_COFFRE, false)
    end
end

local function recherche(ped: string): boolean
    local ok, niveau = appel("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
    return ok and type(niveau) == "number" and niveau > 0 and protection <= 0
end

-- Encadré d'aide du jeu (en haut à gauche), comme ses propres messages.
local function annoncer(quoi: string, detail: string?, au_volant: boolean)
    local inf = INFRACTIONS[quoi]
    local motif = inf.vu
    if quoi == "vitesse" and detail ~= nil then
        motif = string.format("%s (%s)", motif, detail)
    end
    local suite = if au_volant then "Pull over and wait for the officer." else "Stay where you are and wait for the officer."
    local texte = string.format("You were spotted by the police %s. %s", motif, suite)
    -- Message « tip » du jeu (une ligne, celui de l'aide à gauche).
    local ok, id, raison = pcall(vise.gameui.notice, "tip", texte, "", nil, DUREE_AFFICHAGE)
    log(string.format("message tip : %s (%s %s)", texte, tostring(if ok then id else "échec"), tostring(raison)))
end

local function demarrer(ped: string, flic: string, comment: string, quoi: string, detail: string?)
    proteger(ped, true)
    local voiture_flic = en_voiture(flic)
    local s: Scene = {
        flic = flic, etat = "marche", chrono = 0, relance = 0.3, d_avant = math.huge,
        infraction = quoi, detail = detail, voiture = nil,
        patrouille = vehicule(flic),
    }
    garder(flic)
    garder(s.patrouille)
    if quoi == "degats" then
        degats_signales = vehicule(ped)
    end
    annoncer(quoi, detail, en_voiture(ped))
    log(string.format("policier %s, à %.0f m, %s : intervient pour %s", comment, distance(ped, flic),
        if voiture_flic then "en voiture" else "à pied", INFRACTIONS[quoi].nom))
    appel("TASK::CLEAR_PED_TASKS", "h,b->", flic, true)
    if en_voiture(ped) then
        s.etat = "attend_arret" -- vous êtes en voiture : il attend que vous soyez arrêté
    elseif voiture_flic then
        s.etat = "descend"
    end
    scene = s
end

-- Signale une infraction. Un policier à portée intervient ; sinon elle reste en attente un moment.
local function signaler(quoi: string, detail: string?)
    if INFRACTIONS[quoi] == nil then
        log("infraction inconnue : " .. tostring(quoi))
        return
    end
    if scene ~= nil then
        return
    end
    local ped = joueur()
    if ped == nil then
        return
    end
    -- Déjà recherché (1 étoile ou plus) : les infractions mineures ne comptent plus, pas de message.
    if recherche(ped) then
        en_attente = nil
        log(string.format("infraction (%s) ignorée : vous êtes déjà recherché", INFRACTIONS[quoi].nom))
        return
    end
    local flic, comment = nil, nil
    flic, comment = trouver_policier(ped, RAYON_TEMOIN)
    if flic ~= nil then
        en_attente = nil
        demarrer(ped, flic, comment, quoi, detail)
    else
        en_attente = { quoi = quoi, age = 0, detail = detail }
        log(string.format("infraction (%s) sans témoin policier", INFRACTIONS[quoi].nom))
    end
end

-- Passants qui vous voient uriner. La scène est annoncée au jeu comme un événement « choquant » dont vous êtes l'auteur
-- (la même paire que Pickpocket et la glissade, relevée quand on bouscule quelqu'un) ; ceux qui voient la reçoivent
-- directement, et c'est le jeu qui choisit : insulte, dégoût, fuite, coup de poing… selon la personne.
local RAYON_PASSANTS = 20.0 -- m
local MAX_PASSANTS = 6 -- par seconde
local PEE_ECHO = 5.0 -- s : le jeu réentend la scène tant qu'elle dure
local PEE_MAX = 60.0 -- s
local CHOQUANT = {
    "800000002F1A6F6A1A1714581173266B98000200000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000C841000080BF00000000000080BF000080BF000080BF000080BF000080BF00003443FFFFFFFFFFFFFFFF00000100000000000000000000000000000080BF000000000000000000000000",
    "B90000002F1A6F6A1A1714581173266B98000200000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000803F000080BF00000000000080BF000080BF000080BF000080BF000080BF00003443FFFFFFFFFFFFFFFF00000100000000000000000000000000000080BF000000000000000000000000",
}
local pee: { t: number, prochain: number, echo: number, id: number?, vus: { [string]: boolean }, n: number }? = nil

local function choquer(ped: string): number?
    local premier: number? = nil
    for _, hex in CHOQUANT do
        local b = buffer.create(0xA0)
        for i = 0, 0x9F do
            buffer.writeu8(b, i, tonumber(string.sub(hex, i * 2 + 1, i * 2 + 2), 16) :: number)
        end
        buffer.writestring(b, 4, ped, 16) -- l'auteur, c'est vous
        local ok, id = appel("EVENT::_CREATE_SHOCKING_EVENT", "buf->i32", b)
        if premier == nil and ok and type(id) == "number" and id > 0 then
            premier = id
        end
    end
    return premier
end

local function passant(p: string, ped: string): boolean
    if p == ped or est_policier(p) or en_voiture(p) or distance(ped, p) > RAYON_PASSANTS then
        return false
    end
    local _, humain = appel("PED::IS_PED_HUMAN", "h->b", p)
    local _, a_joueur = appel("PED::IS_PED_A_PLAYER", "h->b", p)
    local _, mort = appel("ENTITY::IS_ENTITY_DEAD", "h->b", p)
    if humain ~= true or a_joueur == true or mort == true then
        return false
    end
    -- Lucia ou Jason à vos côtés, un garde du corps : ils restent avec vous.
    local _, lien = appel("PED::GET_RELATIONSHIP_BETWEEN_PEDS", "h,h->i32", p, ped)
    if type(lien) == "number" and lien >= 0 and lien <= 1 then -- 0 compagnon, 1 respect
        return false
    end
    return (voit(p, ped))
end

local function suivre_pee(ped: string, dt: number)
    local s = pee
    if s == nil then
        return
    end
    s.t += dt
    local fini = s.t > PEE_MAX
    if s.t > 2 and vise.exports.has("animations.pose") then
        local ok, nom = pcall(vise.exports.call, "animations.pose")
        fini = fini or ok and nom ~= "Pee"
    elseif s.t > 12 then
        fini = true
    end
    if fini then
        log(string.format("pee : fini, %d passant(s) ont réagi", s.n))
        pee = nil
        return
    end
    if s.t < s.prochain then
        return
    end
    s.prochain = s.t + 1.0
    if s.t >= s.echo then
        s.echo = s.t + PEE_ECHO
        s.id = choquer(ped)
        if s.id == nil then
            log("pee : événement refusé par le jeu")
        end
    end
    local id = s.id
    if id == nil then
        return
    end
    local n = 0
    for _, p in autour("PED::GET_PED_NEARBY_PEDS", "h,buf,i32->", ped, -1) do
        if n >= MAX_PASSANTS then
            break
        end
        if not s.vus[p] and passant(p, ped) then
            s.vus[p] = true
            appel("TASK::TASK_SHOCKING_EVENT_REACT", "h,i32,b->", p, id, false)
            n += 1
        end
    end
    if n > 0 then
        s.n += n
        log(string.format("pee : %d passant(s) choqué(s)", n))
    end
end

-- Point d'entrée pour les autres mods : vise.exports.call("police.infraction", "pee").
-- Pour les autres mods : un délit (vol à la tire…) vu par un policier donne des étoiles, sans amende.
-- Renvoie true si un policier l'a vu.
vise.exports.provide("police.delit", function(pourquoi: string, n: number?): boolean
    local ped = joueur()
    if ped == nil or scene ~= nil then
        return false
    end
    local flic, comment = trouver_policier(ped, RAYON_TEMOIN)
    if flic == nil then
        return false
    end
    log(string.format("délit vu par un policier (%s) : %s", comment, pourquoi))
    local _, niveau = appel("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
    local voulu = n or 1
    if type(niveau) ~= "number" or niveau < voulu then
        etoiles(ped, voulu, pourquoi)
    end
    return true
end)

vise.exports.provide("police.infraction", function(quoi: string, detail: string?)
    if quoi == "pee" then
        pee = { t = 0, prochain = 1.0, echo = 0, id = nil, vus = {}, n = 0 } -- le temps que l'animation commence
    end
    signaler(quoi, detail)
end)

local function proposer_amende(s: Scene)
    local inf = INFRACTIONS[s.infraction]
    local _, solde = appel("VISE::_ADD_CASH", "u32,i64->i64", PORTEFEUILLE, 0)
    local _, banque = appel("VISE::_ADD_CASH", "u32,i64->i64", BANQUE, 0)
    -- Pas assez en liquide : BuckMe. -1 = solde illisible (déjà vu sur ce profil) : on laisse payer quand même.
    local liquide = type(solde) == "number" and solde >= inf.amende
    local peut = liquide or type(banque) ~= "number" or banque < 0 or banque >= inf.amende
    local ouverte, refus = ListMenu.open({
        { text = Textes.ligne(string.format(if liquide then "Pay the fine ($%d)" else "Pay the fine with BuckMe ($%d)", inf.amende)), enabled = peut },
        Textes.ligne("Refuse"),
    })
    if not ouverte then
        log("liste refusée : " .. tostring(refus) .. " ; le policier vous laisse partir")
        relacher(s)
        scene = nil
        return
    end
    s.etat, s.chrono = "choix", 0
    if not peut then
        pcall(vise.gameui.notice, "tip", string.format("Not enough money to pay the fine ($%d).", inf.amende), "", nil, DUREE_AFFICHAGE)
    end
    log(string.format("amende proposée : $%d pour %s (portefeuille $%s, BuckMe $%s)", inf.amende, inf.nom, tostring(solde), tostring(banque)))
end

local function payer(s: Scene)
    local inf = INFRACTIONS[s.infraction]
    local _, avant = appel("VISE::_ADD_CASH", "u32,i64->i64", PORTEFEUILLE, 0)
    local ok, solde, d_ou = false, nil :: any, "portefeuille"
    if type(avant) == "number" and avant >= inf.amende then
        ok, solde = appel("VISE::_ADD_CASH", "u32,i64->i64", PORTEFEUILLE, -inf.amende)
    end
    if not ok or type(solde) ~= "number" or solde < 0 then
        ok, solde = appel("VISE::_ADD_CASH", "u32,i64->i64", BANQUE, -inf.amende)
        d_ou = "BuckMe"
    end
    log(string.format("amende payée (%s) : %s, reste $%s", d_ou, tostring(ok), tostring(solde)))
end

-- Boucle ------------------------------------------------------------------------------------------
log("prêt : infractions mineures (vitesse > limite de la route + " .. TOLERANCE_MPH .. " mph)")
local chrono_route = 0.0
local chrono_vitesse = 0.0
local exces = 0.0
local chrono_degats = 0.0
local degats_pause = 0.0
local chrono_drogue = 0.0
local drogue_avant = false

vise.on_tick(function(dt: number)
    local evt, row = ListMenu.update() -- à appeler à chaque tick, liste ouverte ou non
    local ped = joueur()
    if ped == nil then
        return
    end

    suivre_pee(ped, dt)

    -- Limitation de la route (chaque seconde), en voiture seulement.
    local voiture = if en_voiture(ped) then vehicule(ped) else nil
    if voiture ~= nil then
        chrono_route += dt
        if chrono_route >= 0.5 then
            local ecoule = chrono_route
            chrono_route = 0
            local ok, x, y, z = appel("ENTITY::GET_ENTITY_COORDS", "h,b->v3", voiture, true)
            if ok and type(x) == "number" then
                lire_limite(voiture, x, y, z, ecoule)
            end
        end
    else
        limite_mph = 0
    end

    -- Excès de vitesse : au-dessus du seuil pendant DUREE_EXCES secondes.
    chrono_vitesse += dt
    if chrono_vitesse >= 0.25 then
        local pas = chrono_vitesse
        chrono_vitesse = 0
        local v = if en_voiture(ped) then vehicule(ped) else nil
        if v ~= nil and scene == nil and exces >= 0 and limite_mph > 0 and vitesse_mph(v) > limite_mph + TOLERANCE_MPH then
            exces += pas
            if exces >= DUREE_EXCES then
                exces = -30 -- pas de nouveau signalement avant 30 s
                local mph = vitesse_mph(v)
                log(string.format("excès de vitesse : %.0f mph pour %d", mph, limite_mph))
                local detail = string.format("%d mph in a %d zone", math.floor(mph + 0.5), limite_mph)
                signaler("vitesse", detail)
            end
        elseif exces > 0 then
            exces = 0
        elseif exces < 0 then
            exces = math.min(0, exces + pas)
        end
    end

    -- Drogue (weed, cocaïne… le jeu ne dit pas laquelle) : le personnage vient de passer « défoncé ».
    chrono_drogue += dt
    if chrono_drogue >= 0.5 then
        chrono_drogue = 0
        local okd, defonce = appel("PED::_GET_IS_PED_HIGH", "h->b", ped)
        local maintenant = okd and defonce == true
        if maintenant ~= drogue_avant then
            log(if maintenant then "vous êtes sous l'effet d'une drogue" else "effet de la drogue terminé")
            if maintenant then
                signaler("drogue")
            end
            drogue_avant = maintenant
        end
    end

    -- Voiture endommagée : vous roulez avec une carrosserie ou un moteur trop abîmés.
    chrono_degats += dt
    if degats_pause > 0 then
        degats_pause -= dt
    end
    if chrono_degats >= 1.0 then
        chrono_degats = 0
        local v = if en_voiture(ped) then vehicule(ped) else nil
        if v ~= nil then
            local _, carrosserie = appel("VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32", v)
            local _, moteur = appel("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", v)
            local abime = (type(carrosserie) == "number" and carrosserie >= 0 and carrosserie < CARROSSERIE_MIN)
                or (type(moteur) == "number" and moteur >= 0 and moteur < MOTEUR_MIN)
            if not abime then
                if degats_signales == v then
                    degats_signales = nil -- réparée : de nouveau signalable
                end
            elseif degats_signales ~= v and degats_pause <= 0 and scene == nil and vitesse_kmh(v) > 10 then
                degats_pause = 15 -- non vu : on retente dans 15 s
                log(string.format("voiture endommagée : carrosserie %s, moteur %s", tostring(carrosserie), tostring(moteur)))
                signaler("degats")
            end
        end
    end

    -- Infraction en attente : le jeu a VALIDITE s pour signaler qu'un policier vous a vu.
    local a = en_attente
    if a ~= nil and scene == nil and recherche(ped) then
        en_attente = nil
    elseif a ~= nil and scene == nil then
        a.age += dt
        if a.age > VALIDITE then
            en_attente = nil
        elseif math.floor(a.age) ~= math.floor(a.age - dt) then
            local flic, comment = trouver_policier(ped, RAYON_TEMOIN)
            if flic ~= nil then
                en_attente = nil
                demarrer(ped, flic, comment, a.quoi, a.detail)
            end
        end
    end

    -- Protection contre l'étoile pendant la scène et 10 s après.
    -- Une attaque du policier n'est pas couverte : l'étoile effacée est celle de l'infraction, pas celle-là.
    local attaque = scene ~= nil and existe(scene.flic) and (vrai_mort(scene.flic) or blesse_par(scene.flic, ped))
    if (scene ~= nil or protection > 0) and not attaque then
        local okw, niveau = appel("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
        if okw and niveau == 1 then -- deux étoiles et plus : autre chose qu'une infraction
            appel("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", ped)
            log(string.format("étoile (%d) effacée pendant la scène", niveau))
        end
        if scene == nil then
            protection -= dt
            if protection <= 0 then
                proteger(ped, false)
                log("fin de la protection")
            end
        end
    end

    local s = scene
    if s == nil then
        return
    end
    s.chrono += dt
    if not existe(s.flic) then
        log("le policier a disparu : scène annulée")
        if s.etat == "choix" then
            ListMenu.close()
        end
        if s.etat == "fouille" then
            fermer_coffre(s)
        end
        alarme(s.patrouille, false)
        scene = nil
        protection = 10.0
        return
    end
    if vrai_mort(s.flic) then
        log("le policier est mort : contrôle terminé, vos étoiles restent")
        if s.etat == "choix" then
            ListMenu.close()
        end
        if s.etat == "fouille" then
            fermer_coffre(s)
        end
        alarme(s.patrouille, false)
        rendre(s.patrouille)
        rendre(s.flic)
        scene = nil
        protection = 0
        proteger(ped, false)
        return
    end
    if s.etat == "attend_arret" then
        local v = vehicule(ped)
        local patrouille = if en_voiture(s.flic) then s.patrouille else nil
        -- Poursuite : la patrouille vous suit, sirène allumée (relancée toutes les 4 s).
        if patrouille ~= nil then
            s.relance -= dt
            if s.relance <= 0 then
                if s.chrono <= 1.0 then
                    -- Voiture garée : moteur allumé, sinon elle ne démarre pas pour vous suivre.
                    appel("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", patrouille, true, true, false)
                end
                -- La conduite de l'IA peut couper la sirène : on la remet à chaque relance.
                alarme(patrouille, true, s.chrono > 1.0)
                if s.chrono <= 1.0 then
                    log("poursuite : la patrouille vous suit")
                end
                if v ~= nil then
                    appel("TASK::TASK_VEHICLE_FOLLOW", "h,h,h,f32,u32,i32,b->", s.flic, patrouille, v,
                        POURSUITE_VITESSE, POURSUITE_STYLE, POURSUITE_ECART, false)
                end
                s.relance = 4.0
            end
        end
        local arrete = v == nil or vitesse_kmh(v) < 2
        local proche = patrouille == nil or distance(ped, s.flic) <= DISTANCE_GARE
        if arrete and proche then
            s.voiture = v
            log(string.format("vous êtes arrêté (patrouille à %.0f m)", distance(ped, s.flic)))
            if patrouille ~= nil and v ~= nil then
                s.etat, s.chrono, s.relance = "se_gare", 0, 0
            elseif patrouille ~= nil then
                appel("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", s.flic, patrouille, 1, 1500)
                s.etat, s.chrono = "descend", -0.8 -- laisse le temps de freiner avant de descendre
            else
                venir(s)
            end
        elseif s.chrono > 45 then
            log("vous ne vous êtes pas arrêté")
            relacher(s)
            scene = nil
            etoiles(ped, 1, "refus d'obtempérer")
        end
    elseif s.etat == "se_gare" then
        -- Elle vient se garer dans votre axe, quelques mètres derrière votre voiture, au pas.
        local patrouille = s.patrouille
        local cible = s.voiture
        local gx, gy, gz = nil, nil, nil
        if cible ~= nil then
            gx, gy, gz = derriere(cible, RECUL_GARE)
        end
        if patrouille == nil or gx == nil or gy == nil or gz == nil then
            s.etat, s.chrono = "descend", 0
        else
            s.relance -= dt
            if s.relance <= 0 then
                appel("TASK::TASK_VEHICLE_DRIVE_TO_COORD", "h,h,v3,f32,i32,u64,i32,f32,f32->", s.flic, patrouille,
                    gx, gy, gz, 6.0, 1, 0, 786603, 1.5, 0.0)
                s.relance = 3.0
            end
            local px, py = position(patrouille)
            local reste = if px ~= nil and py ~= nil then math.sqrt((px - gx) ^ 2 + (py - gy) ^ 2) else 0
            if reste < 2.5 or s.chrono > 15 then
                log(string.format("garé derrière vous (%.1f m du point) après %.1f s", reste, s.chrono))
                appel("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", s.flic, patrouille, 1, 1500)
                s.etat, s.chrono = "descend", -0.6
            end
        end
    elseif s.etat == "descend" then
        if s.chrono >= 0 and s.chrono - dt < 0 + 0.001 then
            local v = vehicule(s.flic)
            appel("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,h,u64,i32->", s.flic, v or AUCUN, 0, AUCUN, 0, 0)
        end
        if not en_voiture(s.flic) then
            log(string.format("descendu après %.1f s", s.chrono))
            venir(s)
        elseif s.chrono > 8 then
            log("toujours dans sa voiture après 8 s : abandon")
            relacher(s)
            scene = nil
        end
    elseif s.etat == "marche" then
        -- Il vient jusqu'à vous, plus près quand vous êtes au volant (à la vitre).
        local d = distance(s.flic, ped)
        local proche = if en_voiture(ped) then DISTANCE_VOITURE else DISTANCE_ARRET
        s.relance -= dt
        if s.relance <= 0 then
            if d > s.d_avant - 0.5 or s.d_avant == math.huge then
                appel("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", s.flic, ped, -1, proche, 1.0)
            end
            s.d_avant, s.relance = d, 1.5
        end
        if d <= proche + 0.6 then
            log(string.format("arrivé (%.1f m) après %.1f s : il écrit", d, s.chrono))
            appel("TASK::CLEAR_PED_TASKS", "h,b->", s.flic, false)
            appel("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", s.flic, ped, 600, 0.0, 0.0, 0.0)
            local inf = INFRACTIONS[s.infraction]
            policier_dit(if s.infraction == "vitesse" and s.detail ~= nil
                then "You were going " .. s.detail .. ". License and registration, please."
                else "Hold on. " .. inf.titre .. " is an offence. I'm writing you a ticket.")
            s.etat, s.chrono = "ecrit", 0
        elseif s.chrono > 60 then
            log(string.format("pas arrivé après 60 s (encore %.0f m) : abandon", d))
            relacher(s)
            scene = nil
        end
    elseif s.etat == "va_coffre" or s.etat == "fouille" then
        local v = s.voiture
        if v == nil or not existe(v) then
            venir(s)
        elseif vitesse_kmh(v) > 15 then
            log("vous partez pendant la fouille")
            fermer_coffre(s)
            relacher(s)
            scene = nil
            etoiles(ped, 1, "fuite pendant une fouille")
        elseif s.etat == "va_coffre" then
            s.relance -= dt
            if s.relance <= 0 then
                s.relance = 3.0
                local b = buffer.create(4)
                buffer.writef32(b, 0, -RECUL_COFFRE)
                appel("TASK::TASK_GO_STRAIGHT_TO_COORD_RELATIVE_TO_ENTITY", "h,h,u64,u64,f32,i32,b->", s.flic, v,
                    string.format("0x%08x00000000", buffer.readu32(b, 0)), "0x0", 1.0, 15000, false)
            end
            local x, y = position(s.flic)
            local cx, cy = derriere(v, RECUL_COFFRE)
            local d = if x ~= nil and y ~= nil and cx ~= nil and cy ~= nil then math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2) else math.huge
            if d < 1.0 then
                appel("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", s.flic, v, 800, 0.0, 0.0, 0.0)
                s.etat, s.chrono = "fouille", 0
                log(string.format("au coffre (%.1f m)", d))
            elseif s.chrono > 20 then
                log(string.format("coffre pas atteint (encore %.1f m) : il vient à vous", d))
                venir(s)
            end
        else
            local avant = s.chrono - dt
            if s.chrono > 0.9 and avant <= 0.9 then
                appel("VEHICLE::SET_VEHICLE_DOOR_OPEN", "h,i32,b,b->", v, PORTE_COFFRE, false, false)
            elseif s.chrono > 1.6 and avant <= 1.6 then
                appel("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", s.flic, PENCHE, -1, true, 0, -1.0, false)
            elseif s.chrono > 1.6 + DUREE_FOUILLE then
                local n, nom = armes_du_coffre(v)
                log(string.format("coffre : %s arme(s) %s", tostring(n), tostring(nom)))
                appel("TASK::CLEAR_PED_TASKS", "h,b->", s.flic, false)
                fermer_coffre(s)
                if n ~= nil and n > 0 then
                    aide(if n == 1 then "The officer found a weapon in your trunk." else "The officer found weapons in your trunk.")
                    relacher(s)
                    scene = nil
                    etoiles(ped, 1, "armes dans le coffre")
                else
                    venir(s)
                end
            end
        end
    elseif s.etat == "ecrit" then
        if s.chrono > 0.6 and s.chrono - dt <= 0.6 then
            appel("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->",
                s.flic, CARNET, -1, true, 0, -1.0, false)
        end
        if s.chrono > DUREE_ECRITURE then
            proposer_amende(s)
        end
    elseif s.etat == "choix" then
        if evt == "picked" and row == 1 then
            payer(s)
            policier_dit("Thank you. Have a good day, and watch yourself.")
            relacher(s)
            scene = nil
        elseif (evt == "picked" and row == 2) or evt == "back" then
            -- Refuser, ou quitter la liste : même suite.
            log(if evt == "back" then "liste quittée : vaut refus" else "amende refusée")
            policier_dit("Wrong answer. Don't move!")
            relacher(s)
            scene = nil
            etoiles(ped, 1, "amende refusée")
        elseif s.chrono > 120 then
            log("aucune réponse après 120 s : le policier s'en va")
            ListMenu.close()
            relacher(s)
            scene = nil
        end
    end
end)
