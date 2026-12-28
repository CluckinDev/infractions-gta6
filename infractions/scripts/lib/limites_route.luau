--!strict
-- Limitation de vitesse de la route, celle du jeu (22/12, lue dans le code de la version 1.0.2.1).
-- Commun à Infractions et à Speed on Minimap : garder les deux copies identiques.
-- 1) VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE : la route que suit le véhicule ;
-- 2) sinon, sur une route : PATH::_GET_ROAD_NODE_SPEED_LIMIT du point de route le plus proche.
-- Le « true » final demande des mph ; -1 = inconnue.
local M = {}

local function appel(nom: string, sig: string, ...: any): (boolean, any)
    return pcall(vise.native.call, nom, sig, ...)
end

local function valide(ok: boolean, l: any): number?
    if not ok or type(l) ~= "number" or not (l >= 4.5 and l <= 150) then
        return nil
    end
    local rond = math.floor(l / 5 + 0.5) * 5
    return if math.abs(rond - l) < 1 then rond else math.floor(l + 0.5)
end

-- La limite en mph et sa source ; nil si le jeu n'en connaît pas ici (hors route, bateau…).
function M.lire(veh: string, x: number, y: number, z: number): (number?, string)
    local l = valide(appel("0x0E2EAF351DD42328", "h,b->f32", veh, true))
    if l ~= nil then
        return l, "segment"
    end
    local ok, sur = appel("0x03AC94F6EDA40B54", "v3->b", x, y, z)
    if not ok or sur ~= true then
        return nil, "hors route"
    end
    local cap, voies = buffer.create(16), buffer.create(16)
    local okn, id = appel("0x58088992BEEB1557", "v3,i32,buf,buf,i32->i32", x, y, z, 1, cap, voies, 0)
    if not okn or type(id) ~= "number" or id == -1 then
        return nil, "aucun point de route"
    end
    local okv, bon = appel("0x0B0F4C34A7D65FD5", "i32->b", id)
    if not okv or bon ~= true then
        return nil, "point de route invalide"
    end
    return valide(appel("0x59394921903842F9", "i32,b->f32", id, true)), "point de route"
end

return M
