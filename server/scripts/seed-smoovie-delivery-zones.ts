#!/usr/bin/env tsx
/**
 * Seed Smoovie's delivery zones from the tenant's "SMOOVIE FOOD DELIVERY" price
 * sheet (SMOOVIE RESTURANT PRICES.xlsx, sheet "AUGUST"): each Accra destination
 * -> its delivery fee (GHS). Names kept as the tenant spelled them (trimmed),
 * sorted A-Z.
 *
 * Idempotent UPSERT — safe to re-run when the monthly sheet changes: matches an
 * existing zone by lowercased name and updates its fee/order, else creates it.
 * (deliveryZoneService.create() throws 409 on a duplicate name, so a plain
 * create loop is NOT re-runnable — hence the list()+update path.)
 *
 * Fees are passed in MAJOR units (GHS); the service converts to cents.
 * estimatedTime is set to 0 (the sheet has no ETA; the storefront picker only
 * shows "~N min" when > 0). No API deploy is needed — the live API already
 * exposes deliveryZones via /storefront-config.
 *
 * Usage:
 *   cd server && npx tsx scripts/seed-smoovie-delivery-zones.ts --dry-run
 *   cd server && npx tsx scripts/seed-smoovie-delivery-zones.ts
 *   cd server && npx tsx scripts/seed-smoovie-delivery-zones.ts --tenant=<tenantId>
 *
 * Requires sheez ADC: `gcloud auth application-default login` (deploy
 * account) or GOOGLE_APPLICATION_CREDENTIALS -> a sheez service-account JSON.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { deliveryZoneService } from '../src/services/delivery-zone.service.js';

const TENANT_SLUG = 'smoovie';
const DRY_RUN = process.argv.includes('--dry-run');
const TENANT_ARG = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];

// Destination -> delivery fee (GHS). Parsed from SMOOVIE RESTURANT PRICES.xlsx
// ("AUGUST"), trimmed + de-duped by name, kept as the tenant spelled them
// (incl. quirks like "37 MILTARY HOSPITAL"), sorted A-Z. 106 zones. sortOrder
// follows this array order.
const ZONES: { name: string; fee: number }[] = [
  { name: "18 JUNCTION", fee: 88 },
  { name: "37 MILTARY HOSPITAL", fee: 55 },
  { name: "ABEASE", fee: 15 },
  { name: "ABELEKUMA CURVE", fee: 35 },
  { name: "ABELEKUMA NIC", fee: 45 },
  { name: "ABELEMKPE", fee: 60 },
  { name: "ABOKOBI", fee: 60 },
  { name: "ACCRA MALL", fee: 50 },
  { name: "ACCRA TUDU", fee: 60 },
  { name: "ACHIMOTA", fee: 40 },
  { name: "ADABRAKA", fee: 60 },
  { name: "ADENTA", fee: 70 },
  { name: "ADJIRINGANOR", fee: 80 },
  { name: "AGEGE", fee: 68 },
  { name: "AGOBA", fee: 60 },
  { name: "AIRPORT", fee: 45 },
  { name: "AIRPORT HILLS", fee: 75 },
  { name: "ALAAJO", fee: 51 },
  { name: "AMASAMAN", fee: 12 },
  { name: "ANYAA", fee: 50 },
  { name: "ASHALAJA", fee: 30 },
  { name: "ASHALEY BOTWE", fee: 78 },
  { name: "ASHIAMAN", fee: 140 },
  { name: "ASHONGMAN ESTATES", fee: 40 },
  { name: "ATOMIC DOWN", fee: 40 },
  { name: "AWOSHIE", fee: 50 },
  { name: "AYIMENSA", fee: 92 },
  { name: "BANANA INN", fee: 69 },
  { name: "BORTEYMAN", fee: 88 },
  { name: "BURMA CAMP", fee: 80 },
  { name: "CANTOMENTS", fee: 65 },
  { name: "CIRCLE", fee: 57 },
  { name: "DANSOMAN", fee: 65 },
  { name: "DARKUMAN", fee: 60 },
  { name: "DOBOLO", fee: 25 },
  { name: "DODOWA", fee: 140 },
  { name: "DOME", fee: 46 },
  { name: "DZORWULU", fee: 50 },
  { name: "EAST LEGON", fee: 66 },
  { name: "EAST LEGON HILLS", fee: 99 },
  { name: "GBAWE", fee: 73 },
  { name: "GIMPA", fee: 57 },
  { name: "HAATSO", fee: 55 },
  { name: "KANESHIE", fee: 60 },
  { name: "KASOA", fee: 105 },
  { name: "KOKROBITE", fee: 110 },
  { name: "KOLEBU", fee: 70 },
  { name: "KOTOBABI", fee: 50 },
  { name: "KWABENYA", fee: 35 },
  { name: "KWASHIEMAN", fee: 58 },
  { name: "LABADI", fee: 70 },
  { name: "LABOMA", fee: 74 },
  { name: "LABONE", fee: 69 },
  { name: "LAKESIDE", fee: 83 },
  { name: "LAPAZ", fee: 49 },
  { name: "LASHIBI", fee: 95 },
  { name: "LEGON CAMPUS", fee: 70 },
  { name: "MACARTY", fee: 65 },
  { name: "MADINA", fee: 70 },
  { name: "MALLAM", fee: 57 },
  { name: "MAMOBI", fee: 65 },
  { name: "MILE 7", fee: 50 },
  { name: "MINISTRIES", fee: 65 },
  { name: "NANAKROM", fee: 86 },
  { name: "NEW LEGON", fee: 90 },
  { name: "NEW TOWN", fee: 56 },
  { name: "NIMA", fee: 60 },
  { name: "NORTH KANESHIE", fee: 55 },
  { name: "NUNGUA", fee: 90 },
  { name: "ODORKOR", fee: 55 },
  { name: "ODUMASE", fee: 20 },
  { name: "OFANKOR", fee: 35 },
  { name: "OGBOJO", fee: 71 },
  { name: "OKPONGOLO", fee: 60 },
  { name: "OLEBU", fee: 35 },
  { name: "OSU", fee: 69 },
  { name: "OYARIFA", fee: 86 },
  { name: "OYARIFA SCHOOL JUN.T", fee: 76 },
  { name: "PANTANG", fee: 70 },
  { name: "PIG FARM", fee: 58 },
  { name: "POKUASI", fee: 25 },
  { name: "RIDGE", fee: 60 },
  { name: "SAKAMAN", fee: 55 },
  { name: "SAKUMONO ESTATE", fee: 94 },
  { name: "SANTA MARIA", fee: 56 },
  { name: "SAPEMAN", fee: 28 },
  { name: "SCH JUN SOWUTUOM", fee: 45 },
  { name: "SCH JUN TAXI RANK", fee: 105 },
  { name: "SHIASHIE", fee: 60 },
  { name: "SHIASHIE MELCOM", fee: 79 },
  { name: "SOWUTOWM", fee: 45 },
  { name: "SPINTEX", fee: 80 },
  { name: "STADIUM ROAD", fee: 20 },
  { name: "TABORA", fee: 49 },
  { name: "TAIFA", fee: 40 },
  { name: "TANTRA HILLS", fee: 38 },
  { name: "TEMA", fee: 130 },
  { name: "TESANO", fee: 40 },
  { name: "TESHIE", fee: 89 },
  { name: "TETEGU", fee: 87 },
  { name: "TRASAACO", fee: 85 },
  { name: "TSE ADDO", fee: 85 },
  { name: "UGMC LEGON", fee: 55 },
  { name: "UPSA", fee: 68 },
  { name: "WEIJA", fee: 83 },
  { name: "WEST LANDS", fee: 60 },
];

async function main() {
  const db = appDb();
  let tenantId = TENANT_ARG;
  if (!tenantId) {
    const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
    if (snap.empty) {
      console.error(`Tenant with slug "${TENANT_SLUG}" not found. Provision it first.`);
      process.exit(1);
    }
    tenantId = snap.docs[0].id;
  }

  console.log(
    `Seeding ${ZONES.length} delivery zones for tenant ${tenantId} (${TENANT_SLUG})` +
      (DRY_RUN ? '  [DRY RUN — no writes]' : ''),
  );

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const existing = await deliveryZoneService.list();
      const byName = new Map(existing.map((z) => [z.name.trim().toLowerCase(), z]));

      let created = 0;
      let updated = 0;
      let unchanged = 0;

      for (let i = 0; i < ZONES.length; i++) {
        const z = ZONES[i];
        const match = byName.get(z.name.toLowerCase());
        if (match) {
          const feeChanged = Number(match.deliveryFee) !== z.fee;
          const orderChanged = match.sortOrder !== i;
          if (feeChanged || orderChanged) {
            if (!DRY_RUN) {
              await deliveryZoneService.update(match.id, { deliveryFee: z.fee, sortOrder: i });
            }
            console.log(`  ~ ${z.name}  ₵${match.deliveryFee} -> ₵${z.fee}`);
            updated++;
          } else {
            unchanged++;
          }
        } else {
          if (!DRY_RUN) {
            await deliveryZoneService.create({
              name: z.name,
              deliveryFee: z.fee,
              sortOrder: i,
              estimatedTime: 0,
              areas: [],
            });
          }
          console.log(`  + ${z.name}  ₵${z.fee}`);
          created++;
        }
      }

      console.log(
        `\nDone. created=${created} updated=${updated} unchanged=${unchanged} total=${ZONES.length}` +
          (DRY_RUN ? '  (dry run — nothing written)' : ''),
      );
    },
  );

  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
