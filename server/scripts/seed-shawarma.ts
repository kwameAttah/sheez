#!/usr/bin/env tsx
/**
 * Seed script for the Shawarma Joint tenant.
 *
 * Connects to the already-provisioned tenant schema and populates it with
 * realistic mock data: categories, products, staff, customers, delivery zones,
 * tables, coupons, POS sessions, sales, and delivery orders.
 *
 * Usage:
 *   tsx server/scripts/seed-shawarma.ts
 */

import path from 'path';
import dotenv from 'dotenv';

// Load env files (server/.env first for ENCRYPTION_KEY, then root for fallback)
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { PrismaClient } from '@prisma/client';
import bcrypt from 'bcryptjs';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function daysAgo(n: number, hours = 12, mins = 0): Date {
  const d = new Date();
  d.setDate(d.getDate() - n);
  d.setHours(hours, mins, 0, 0);
  return d;
}

function receiptNumber(date: Date, seq: number): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `RCP-${y}${m}${d}-${String(seq).padStart(4, '0')}`;
}

function orderNumber(date: Date, seq: number): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `DEL-${y}${m}${d}-${String(seq).padStart(4, '0')}`;
}

function sessionNumber(date: Date, seq: number): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}${m}${d}-${String(seq).padStart(3, '0')}`;
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  // 1. Look up tenant in central DB and decrypt its database URL
  const tenant = await centralPrisma.tenant.findUnique({
    where: { slug: 'shawarma-joint' },
  });

  if (!tenant) {
    console.error('Tenant "shawarma-joint" not found. Run provision-tenant.ts first.');
    process.exit(1);
  }

  const dbUrl = decrypt(tenant.dbUrl);
  const prisma = new PrismaClient({
    log: ['error'],
    datasources: { db: { url: dbUrl } },
  });

  try {
    console.log('🌱 Seeding Shawarma Joint tenant...\n');

    // ==================== Store Settings ====================
    await prisma.storeSettings.update({
      where: { id: 'store' },
      data: {
        name: 'Shawarma Joint',
        address: '14 Oxford Street, Osu, Accra',
        phone: '+233 24 555 1234',
        email: 'hello@shawarmajoint.com',
        currency: 'GHS',
        currencySymbol: 'GH₵',
        receiptHeader: 'Shawarma Joint — Fresh & Authentic',
        receiptFooter: 'Thank you! See you again soon!',
      },
    });
    console.log('✅ Store settings updated');

    // ==================== Staff ====================
    const staffData = [
      { email: 'manager@shawarmajoint.com', name: 'Kwame Asante', role: 'MANAGER' as const, password: 'manager123', phone: '+233 24 555 2001' },
      { email: 'cashier@shawarmajoint.com', name: 'Ama Serwaa', role: 'CASHIER' as const, password: 'cashier123', phone: '+233 24 555 2002' },
      { email: 'kitchen@shawarmajoint.com', name: 'Yusuf Ibrahim', role: 'KITCHEN' as const, password: 'kitchen123', phone: '+233 24 555 2003' },
      { email: 'driver@shawarmajoint.com', name: 'Daniel Mensah', role: 'DRIVER' as const, password: 'driver123', phone: '+233 24 555 2004' },
    ];

    const staffUsers: Record<string, string> = {};
    for (const s of staffData) {
      const hashed = await bcrypt.hash(s.password, 10);
      const user = await prisma.user.upsert({
        where: { email: s.email },
        update: {},
        create: {
          email: s.email,
          name: s.name,
          role: s.role,
          password: hashed,
          phone: s.phone,
          isActive: true,
          mustChangePassword: false,
        },
      });
      staffUsers[s.role] = user.id;
    }

    // Get admin user
    const admin = await prisma.user.findFirst({ where: { role: 'ADMIN' } });
    if (!admin) {
      console.error('No admin user found in tenant schema.');
      process.exit(1);
    }
    staffUsers['ADMIN'] = admin.id;
    console.log('✅ Staff created (4 users)');

    // ==================== Sync Email Lookups ====================
    const allUsers = await prisma.user.findMany({
      select: { id: true, email: true, role: true, isActive: true },
    });

    for (const user of allUsers) {
      await centralPrisma.tenantEmailLookup.upsert({
        where: { email_tenantId: { email: user.email, tenantId: tenant.id } },
        update: { userId: user.id, role: user.role, isActive: user.isActive },
        create: {
          email: user.email,
          tenantId: tenant.id,
          userId: user.id,
          role: user.role,
          isActive: user.isActive,
        },
      });
    }
    console.log(`✅ Email lookups synced (${allUsers.length} users)`);

    // ==================== Categories ====================
    const categoryData = [
      { name: 'Shawarma Wraps', description: 'Authentic shawarma wraps', color: '#E11D48', sortOrder: 0 },
      { name: 'Platters & Bowls', description: 'Hearty platters and bowls', color: '#F59E0B', sortOrder: 1 },
      { name: 'Sides & Extras', description: 'Perfect accompaniments', color: '#10B981', sortOrder: 2 },
      { name: 'Sauces & Dips', description: 'Signature sauces', color: '#8B5CF6', sortOrder: 3 },
      { name: 'Drinks', description: 'Refreshing beverages', color: '#3B82F6', sortOrder: 4 },
      { name: 'Desserts', description: 'Sweet finishes', color: '#EC4899', sortOrder: 5 },
    ];

    const categories: Record<string, string> = {};
    for (const c of categoryData) {
      const cat = await prisma.category.upsert({
        where: { name: c.name },
        update: {},
        create: c,
      });
      categories[c.name] = cat.id;
    }
    console.log('✅ Categories created (6)');

    // ==================== Products ====================
    const productData = [
      // Shawarma Wraps (8)
      { name: 'Chicken Shawarma (Regular)', sku: 'SHW0001', costPrice: 12, sellingPrice: 25, quantity: 100, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1561651188-d207bbec4ec3?w=400&h=300&fit=crop' },
      { name: 'Chicken Shawarma (Large)', sku: 'SHW0002', costPrice: 16, sellingPrice: 35, quantity: 80, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1529006557810-274b9b2fc783?w=400&h=300&fit=crop' },
      { name: 'Beef Shawarma (Regular)', sku: 'SHW0003', costPrice: 15, sellingPrice: 30, quantity: 80, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1644672838974-7e3b59dbb3db?w=400&h=300&fit=crop' },
      { name: 'Beef Shawarma (Large)', sku: 'SHW0004', costPrice: 20, sellingPrice: 40, quantity: 60, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1628840042765-356cda07504e?w=400&h=300&fit=crop' },
      { name: 'Mixed Shawarma (Chicken & Beef)', sku: 'SHW0005', costPrice: 18, sellingPrice: 38, quantity: 50, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1626700051175-6818013e1d4f?w=400&h=300&fit=crop' },
      { name: 'Falafel Shawarma (Vegetarian)', sku: 'SHW0006', costPrice: 10, sellingPrice: 22, quantity: 60, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1593001874117-c99c800e3eb1?w=400&h=300&fit=crop' },
      { name: 'Lamb Shawarma', sku: 'SHW0007', costPrice: 22, sellingPrice: 45, quantity: 40, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1615937657715-bc7b4b7962c1?w=400&h=300&fit=crop' },
      { name: 'Spicy Chicken Shawarma', sku: 'SHW0008', costPrice: 14, sellingPrice: 28, quantity: 70, categoryId: categories['Shawarma Wraps'], image: 'https://images.unsplash.com/photo-1551782450-a2132b4ba21d?w=400&h=300&fit=crop' },

      // Platters & Bowls (4)
      { name: 'Chicken Shawarma Platter', sku: 'PLT0001', costPrice: 20, sellingPrice: 45, quantity: 40, categoryId: categories['Platters & Bowls'], image: 'https://images.unsplash.com/photo-1540914124281-342587941389?w=400&h=300&fit=crop' },
      { name: 'Beef Shawarma Platter', sku: 'PLT0002', costPrice: 25, sellingPrice: 50, quantity: 35, categoryId: categories['Platters & Bowls'], image: 'https://images.unsplash.com/photo-1544025162-d76694265947?w=400&h=300&fit=crop' },
      { name: 'Mixed Grill Platter', sku: 'PLT0003', costPrice: 30, sellingPrice: 60, quantity: 25, categoryId: categories['Platters & Bowls'], image: 'https://images.unsplash.com/photo-1555939594-58d7cb561ad1?w=400&h=300&fit=crop' },
      { name: 'Falafel Bowl', sku: 'PLT0004', costPrice: 15, sellingPrice: 32, quantity: 30, categoryId: categories['Platters & Bowls'], image: 'https://images.unsplash.com/photo-1512621776951-a57141f2eefd?w=400&h=300&fit=crop' },

      // Sides & Extras (6)
      { name: 'French Fries (Regular)', sku: 'SID0001', costPrice: 4, sellingPrice: 10, quantity: 150, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1573080496219-bb080dd4f877?w=400&h=300&fit=crop' },
      { name: 'French Fries (Large)', sku: 'SID0002', costPrice: 6, sellingPrice: 15, quantity: 100, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1630384060421-cb20d0e0649d?w=400&h=300&fit=crop' },
      { name: 'Coleslaw', sku: 'SID0003', costPrice: 3, sellingPrice: 8, quantity: 80, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1625938145744-e380515399bf?w=400&h=300&fit=crop' },
      { name: 'Hummus', sku: 'SID0004', costPrice: 5, sellingPrice: 12, quantity: 60, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1637949385162-e416762e428f?w=400&h=300&fit=crop' },
      { name: 'Tabbouleh Salad', sku: 'SID0005', costPrice: 5, sellingPrice: 12, quantity: 50, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1534940519139-f860fb3c6e38?w=400&h=300&fit=crop' },
      { name: 'Pita Bread (3 pcs)', sku: 'SID0006', costPrice: 2, sellingPrice: 5, quantity: 200, categoryId: categories['Sides & Extras'], image: 'https://images.unsplash.com/photo-1604382354936-07c5d9983bd3?w=400&h=300&fit=crop' },

      // Sauces & Dips (4)
      { name: 'Garlic Sauce', sku: 'SAU0001', costPrice: 1, sellingPrice: 3, quantity: 200, categoryId: categories['Sauces & Dips'], image: 'https://images.unsplash.com/photo-1472476443507-c7a5948772fc?w=400&h=300&fit=crop' },
      { name: 'Hot Sauce', sku: 'SAU0002', costPrice: 1, sellingPrice: 3, quantity: 200, categoryId: categories['Sauces & Dips'], image: 'https://images.unsplash.com/photo-1590301157890-4810ed352733?w=400&h=300&fit=crop' },
      { name: 'Tahini Sauce', sku: 'SAU0003', costPrice: 2, sellingPrice: 4, quantity: 150, categoryId: categories['Sauces & Dips'], image: 'https://images.unsplash.com/photo-1563379926898-05f4575a45d8?w=400&h=300&fit=crop' },
      { name: 'Toum (Extra Garlic)', sku: 'SAU0004', costPrice: 2, sellingPrice: 5, quantity: 100, categoryId: categories['Sauces & Dips'], image: 'https://images.unsplash.com/photo-1600626333392-59a17edc23e6?w=400&h=300&fit=crop' },

      // Drinks (7)
      { name: 'Coca Cola 500ml', sku: 'DRK0001', costPrice: 3, sellingPrice: 8, quantity: 120, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1554866585-cd94860890b7?w=400&h=300&fit=crop' },
      { name: 'Fanta Orange 500ml', sku: 'DRK0002', costPrice: 3, sellingPrice: 8, quantity: 100, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1624552184280-9e9631bbeee9?w=400&h=300&fit=crop' },
      { name: 'Sprite 500ml', sku: 'DRK0003', costPrice: 3, sellingPrice: 8, quantity: 100, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1625772299848-391b6a87d7b3?w=400&h=300&fit=crop' },
      { name: 'Water 500ml', sku: 'DRK0004', costPrice: 1, sellingPrice: 3, quantity: 300, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1548839140-29a749e1cf4d?w=400&h=300&fit=crop' },
      { name: 'Fresh Lemonade', sku: 'DRK0005', costPrice: 4, sellingPrice: 10, quantity: 50, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1621263764928-df1444c5e859?w=400&h=300&fit=crop' },
      { name: 'Ayran (Yogurt Drink)', sku: 'DRK0006', costPrice: 3, sellingPrice: 8, quantity: 60, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1571934811356-5cc061b6821f?w=400&h=300&fit=crop' },
      { name: 'Malt Drink', sku: 'DRK0007', costPrice: 4, sellingPrice: 10, quantity: 80, categoryId: categories['Drinks'], image: 'https://images.unsplash.com/photo-1558642452-9d2a7deb7f62?w=400&h=300&fit=crop' },

      // Desserts (3)
      { name: 'Baklava (3 pcs)', sku: 'DST0001', costPrice: 5, sellingPrice: 12, quantity: 40, categoryId: categories['Desserts'], image: 'https://images.unsplash.com/photo-1519676867240-f03562e64548?w=400&h=300&fit=crop' },
      { name: 'Kunafa', sku: 'DST0002', costPrice: 8, sellingPrice: 18, quantity: 30, categoryId: categories['Desserts'], image: 'https://images.unsplash.com/photo-1579888944880-d98341245702?w=400&h=300&fit=crop' },
      { name: 'Ice Cream (Vanilla)', sku: 'DST0003', costPrice: 4, sellingPrice: 10, quantity: 50, categoryId: categories['Desserts'], image: 'https://images.unsplash.com/photo-1497034825429-c343d7c6a68f?w=400&h=300&fit=crop' },
    ];

    const products: Record<string, { id: string; name: string; sku: string; sellingPrice: number }> = {};
    for (const p of productData) {
      const product = await prisma.product.upsert({
        where: { sku: p.sku },
        update: { image: p.image },
        create: p,
      });
      products[p.sku] = { id: product.id, name: product.name, sku: p.sku, sellingPrice: p.sellingPrice };
    }
    console.log(`✅ Products created (${productData.length})`);

    // ==================== Customers ====================
    const tiers = await prisma.customerTier.findMany();
    const tierMap: Record<string, string> = {};
    for (const t of tiers) {
      tierMap[t.name] = t.id;
    }

    const customerData = [
      // VIP (3)
      { name: 'Kofi Boateng', phone: '+233201000001', email: 'kofi@example.com', defaultAddress: '22 Cantonments Rd, Cantonments', totalOrders: 65, totalSpent: 2800, tierId: tierMap['VIP'] },
      { name: 'Abena Mensah', phone: '+233201000002', email: 'abena@example.com', defaultAddress: '5 Ring Road East, Osu', totalOrders: 55, totalSpent: 2200, tierId: tierMap['VIP'] },
      { name: 'Nana Agyemang', phone: '+233201000003', email: 'nana@example.com', defaultAddress: '18 Liberation Rd, Airport Residential', totalOrders: 52, totalSpent: 1800, tierId: tierMap['VIP'] },
      // Loyal (3)
      { name: 'Akua Owusu', phone: '+233201000004', email: 'akua@example.com', defaultAddress: '7 Spintex Rd, Spintex', totalOrders: 35, totalSpent: 950, tierId: tierMap['Loyal'] },
      { name: 'Kwadwo Asare', phone: '+233201000005', email: null, defaultAddress: '33 Labone Crescent, Labone', totalOrders: 28, totalSpent: 750, tierId: tierMap['Loyal'] },
      { name: 'Efua Appiah', phone: '+233201000006', email: 'efua@example.com', defaultAddress: '12 East Legon Ext., East Legon', totalOrders: 22, totalSpent: 600, tierId: tierMap['Loyal'] },
      // Regular (3)
      { name: 'Yaw Darko', phone: '+233201000007', email: null, defaultAddress: '9 Osu Badu St, Osu', totalOrders: 12, totalSpent: 350, tierId: tierMap['Regular'] },
      { name: 'Esi Amoah', phone: '+233201000008', email: 'esi@example.com', defaultAddress: '15 Dzorwulu Rd, Dzorwulu', totalOrders: 8, totalSpent: 220, tierId: tierMap['Regular'] },
      { name: 'Kweku Mensah', phone: '+233201000009', email: null, defaultAddress: '3 Adabraka Rd, Adabraka', totalOrders: 6, totalSpent: 180, tierId: tierMap['Regular'] },
      // New (3)
      { name: 'Adjoa Sarpong', phone: '+233201000010', email: 'adjoa@example.com', defaultAddress: '28 Community 25, Tema', totalOrders: 3, totalSpent: 95, tierId: tierMap['New'] },
      { name: 'Kojo Bediako', phone: '+233201000011', email: null, defaultAddress: '6 Tudu Rd, Tudu', totalOrders: 1, totalSpent: 35, tierId: tierMap['New'] },
      { name: 'Ama Antwi', phone: '+233201000012', email: null, defaultAddress: '11 James Town Ave', totalOrders: 0, totalSpent: 0, tierId: tierMap['New'] },
    ];

    const customers: { id: string; name: string; phone: string; address: string }[] = [];
    for (const c of customerData) {
      const customer = await prisma.customer.upsert({
        where: { phone: c.phone },
        update: {},
        create: {
          name: c.name,
          phone: c.phone,
          email: c.email,
          defaultAddress: c.defaultAddress,
          totalOrders: c.totalOrders,
          totalSpent: c.totalSpent,
          tierId: c.tierId,
        },
      });
      customers.push({ id: customer.id, name: c.name, phone: c.phone, address: c.defaultAddress });
    }
    console.log('✅ Customers created (12)');

    // ==================== Delivery Zones ====================
    const zoneData = [
      { name: 'Osu / Labone', description: 'Osu, Labone, Cantonments area', areas: ['Osu', 'Labone', 'Cantonments'], deliveryFee: 5, estimatedTime: 15, sortOrder: 0 },
      { name: 'East Legon / Airport', description: 'East Legon, Airport Residential, Dzorwulu', areas: ['East Legon', 'Airport Residential', 'Dzorwulu'], deliveryFee: 8, estimatedTime: 25, sortOrder: 1 },
      { name: 'Accra Central', description: 'Adabraka, Tudu, Makola, James Town', areas: ['Adabraka', 'Tudu', 'Makola', 'James Town'], deliveryFee: 10, estimatedTime: 30, sortOrder: 2 },
      { name: 'Tema / Spintex', description: 'Tema, Spintex Road, Community 25', areas: ['Tema', 'Spintex Road', 'Community 25'], deliveryFee: 15, estimatedTime: 45, sortOrder: 3 },
    ];

    const zones: Record<string, string> = {};
    for (const z of zoneData) {
      const zone = await prisma.deliveryZone.upsert({
        where: { name: z.name },
        update: {},
        create: z,
      });
      zones[z.name] = zone.id;
    }
    console.log('✅ Delivery zones created (4)');

    // ==================== Tables ====================
    const tableData = [
      { number: '1', name: 'Window 1', capacity: 2, sortOrder: 0 },
      { number: '2', name: 'Window 2', capacity: 2, sortOrder: 1 },
      { number: '3', name: 'Center 1', capacity: 4, sortOrder: 2 },
      { number: '4', name: 'Center 2', capacity: 4, sortOrder: 3 },
      { number: '5', name: 'Corner Booth', capacity: 6, sortOrder: 4 },
      { number: '6', name: 'Outdoor', capacity: 6, sortOrder: 5 },
    ];

    for (const t of tableData) {
      await prisma.table.upsert({
        where: { number: t.number },
        update: {},
        create: t,
      });
    }
    console.log('✅ Tables created (6)');

    // ==================== Coupons ====================
    const couponData = [
      {
        code: 'WELCOME15',
        name: 'Welcome 15% Off',
        description: 'Welcome discount for new customers',
        type: 'PERCENTAGE' as const,
        value: 15,
        maxDiscountCap: 10,
        appliesTo: 'ORDER_ITEMS' as const,
        status: 'ACTIVE' as const,
        channel: 'ALL' as const,
        startDate: new Date('2026-01-01'),
      },
      {
        code: 'SHAWARMA5',
        name: 'GH₵5 Off Shawarma',
        description: 'GH₵5 off any shawarma wrap',
        type: 'FIXED_AMOUNT' as const,
        value: 5,
        appliesTo: 'ORDER_ITEMS' as const,
        status: 'ACTIVE' as const,
        channel: 'ALL' as const,
        startDate: new Date('2026-01-15'),
      },
      {
        code: 'FREEDELIVERY',
        name: 'Free Delivery',
        description: 'Free delivery on online orders',
        type: 'FIXED_AMOUNT' as const,
        value: 100,
        appliesTo: 'DELIVERY_FEE' as const,
        status: 'ACTIVE' as const,
        channel: 'ONLINE' as const,
        startDate: new Date('2026-01-01'),
      },
      {
        code: 'COMBO20',
        name: '20% Off Platters',
        description: '20% off platters, max cap GH₵15',
        type: 'PERCENTAGE' as const,
        value: 20,
        maxDiscountCap: 15,
        appliesTo: 'ORDER_ITEMS' as const,
        status: 'ACTIVE' as const,
        channel: 'ALL' as const,
        startDate: new Date('2026-02-01'),
      },
    ];

    for (const c of couponData) {
      await prisma.coupon.upsert({
        where: { code: c.code },
        update: {},
        create: c,
      });
    }
    console.log('✅ Coupons created (4)');

    // ==================== POS Sessions ====================
    const cashierId = staffUsers['CASHIER'];
    const managerId = staffUsers['MANAGER'];

    const sessions: { id: string; date: Date; number: string }[] = [];

    // Session 1: 14 days ago (closed)
    const s1Date = daysAgo(14, 8, 0);
    const s1 = await prisma.pOSSession.upsert({
      where: { sessionNumber: sessionNumber(s1Date, 1) },
      update: {},
      create: {
        sessionNumber: sessionNumber(s1Date, 1),
        status: 'CLOSED',
        openedAt: s1Date,
        openingCash: 200,
        openedById: cashierId,
        closedAt: new Date(s1Date.getTime() + 10 * 60 * 60 * 1000),
        closingCash: 850,
        expectedCash: 840,
        cashDifference: 10,
        closedById: managerId,
        totalSales: 640,
        totalTransactions: 5,
      },
    });
    sessions.push({ id: s1.id, date: s1Date, number: s1.sessionNumber });

    // Session 2: 7 days ago (closed)
    const s2Date = daysAgo(7, 9, 0);
    const s2 = await prisma.pOSSession.upsert({
      where: { sessionNumber: sessionNumber(s2Date, 1) },
      update: {},
      create: {
        sessionNumber: sessionNumber(s2Date, 1),
        status: 'CLOSED',
        openedAt: s2Date,
        openingCash: 200,
        openedById: cashierId,
        closedAt: new Date(s2Date.getTime() + 10 * 60 * 60 * 1000),
        closingCash: 1200,
        expectedCash: 1190,
        cashDifference: 10,
        closedById: managerId,
        totalSales: 990,
        totalTransactions: 8,
      },
    });
    sessions.push({ id: s2.id, date: s2Date, number: s2.sessionNumber });

    // Session 3: 3 days ago (closed)
    const s3Date = daysAgo(3, 8, 30);
    const s3 = await prisma.pOSSession.upsert({
      where: { sessionNumber: sessionNumber(s3Date, 1) },
      update: {},
      create: {
        sessionNumber: sessionNumber(s3Date, 1),
        status: 'CLOSED',
        openedAt: s3Date,
        openingCash: 200,
        openedById: cashierId,
        closedAt: new Date(s3Date.getTime() + 11 * 60 * 60 * 1000),
        closingCash: 960,
        expectedCash: 950,
        cashDifference: 10,
        closedById: managerId,
        totalSales: 750,
        totalTransactions: 7,
      },
    });
    sessions.push({ id: s3.id, date: s3Date, number: s3.sessionNumber });

    console.log('✅ POS sessions created (3 closed)');

    // ==================== Sample Sales (20) ====================
    const P = products;
    type PM = 'CASH' | 'MOBILE_MONEY' | 'CARD';
    type OT = 'DINE_IN' | 'TAKE_AWAY';

    interface SaleDef {
      daysAgo: number;
      hour: number;
      min: number;
      sessionIdx: number;
      orderType: OT;
      paymentMethod: PM;
      items: { sku: string; qty: number }[];
      customerIdx?: number;
    }

    const saleDefs: SaleDef[] = [
      // Session 1 (14 days ago) — 5 sales
      { daysAgo: 14, hour: 9, min: 15, sessionIdx: 0, orderType: 'DINE_IN', paymentMethod: 'CASH', items: [{ sku: 'SHW0001', qty: 2 }, { sku: 'DRK0001', qty: 2 }], customerIdx: 0 },
      { daysAgo: 14, hour: 10, min: 30, sessionIdx: 0, orderType: 'TAKE_AWAY', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0003', qty: 1 }, { sku: 'SID0001', qty: 1 }, { sku: 'SAU0001', qty: 1 }] },
      { daysAgo: 14, hour: 12, min: 0, sessionIdx: 0, orderType: 'DINE_IN', paymentMethod: 'CARD', items: [{ sku: 'PLT0003', qty: 1 }, { sku: 'DRK0005', qty: 2 }], customerIdx: 1 },
      { daysAgo: 14, hour: 13, min: 45, sessionIdx: 0, orderType: 'TAKE_AWAY', paymentMethod: 'CASH', items: [{ sku: 'SHW0008', qty: 3 }, { sku: 'SAU0002', qty: 2 }] },
      { daysAgo: 14, hour: 17, min: 0, sessionIdx: 0, orderType: 'DINE_IN', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0007', qty: 1 }, { sku: 'SID0004', qty: 1 }, { sku: 'DRK0006', qty: 1 }, { sku: 'DST0001', qty: 1 }], customerIdx: 2 },

      // Session 2 (7 days ago) — 8 sales
      { daysAgo: 7, hour: 9, min: 30, sessionIdx: 1, orderType: 'TAKE_AWAY', paymentMethod: 'CASH', items: [{ sku: 'SHW0001', qty: 1 }, { sku: 'DRK0004', qty: 1 }] },
      { daysAgo: 7, hour: 10, min: 0, sessionIdx: 1, orderType: 'DINE_IN', paymentMethod: 'CARD', items: [{ sku: 'PLT0001', qty: 2 }, { sku: 'DRK0001', qty: 2 }], customerIdx: 3 },
      { daysAgo: 7, hour: 11, min: 15, sessionIdx: 1, orderType: 'TAKE_AWAY', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0005', qty: 1 }, { sku: 'SID0002', qty: 1 }, { sku: 'SAU0003', qty: 1 }] },
      { daysAgo: 7, hour: 12, min: 30, sessionIdx: 1, orderType: 'DINE_IN', paymentMethod: 'CASH', items: [{ sku: 'SHW0002', qty: 2 }, { sku: 'SID0001', qty: 2 }, { sku: 'DRK0002', qty: 2 }], customerIdx: 4 },
      { daysAgo: 7, hour: 13, min: 0, sessionIdx: 1, orderType: 'TAKE_AWAY', paymentMethod: 'CARD', items: [{ sku: 'SHW0006', qty: 2 }, { sku: 'SID0005', qty: 1 }] },
      { daysAgo: 7, hour: 14, min: 45, sessionIdx: 1, orderType: 'DINE_IN', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'PLT0002', qty: 1 }, { sku: 'DRK0003', qty: 1 }, { sku: 'DST0002', qty: 1 }], customerIdx: 5 },
      { daysAgo: 7, hour: 16, min: 0, sessionIdx: 1, orderType: 'TAKE_AWAY', paymentMethod: 'CASH', items: [{ sku: 'SHW0004', qty: 1 }, { sku: 'SID0003', qty: 1 }] },
      { daysAgo: 7, hour: 18, min: 30, sessionIdx: 1, orderType: 'DINE_IN', paymentMethod: 'CARD', items: [{ sku: 'SHW0001', qty: 1 }, { sku: 'SHW0003', qty: 1 }, { sku: 'DRK0007', qty: 2 }, { sku: 'DST0003', qty: 2 }], customerIdx: 6 },

      // Session 3 (3 days ago) — 7 sales
      { daysAgo: 3, hour: 9, min: 0, sessionIdx: 2, orderType: 'TAKE_AWAY', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0001', qty: 2 }, { sku: 'SAU0001', qty: 2 }] },
      { daysAgo: 3, hour: 10, min: 30, sessionIdx: 2, orderType: 'DINE_IN', paymentMethod: 'CASH', items: [{ sku: 'PLT0004', qty: 1 }, { sku: 'SID0006', qty: 2 }, { sku: 'DRK0004', qty: 1 }], customerIdx: 7 },
      { daysAgo: 3, hour: 11, min: 45, sessionIdx: 2, orderType: 'TAKE_AWAY', paymentMethod: 'CARD', items: [{ sku: 'SHW0005', qty: 1 }, { sku: 'SHW0008', qty: 1 }, { sku: 'SID0001', qty: 1 }] },
      { daysAgo: 3, hour: 13, min: 15, sessionIdx: 2, orderType: 'DINE_IN', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'PLT0003', qty: 1 }, { sku: 'DRK0005', qty: 1 }, { sku: 'DST0001', qty: 1 }], customerIdx: 8 },
      { daysAgo: 3, hour: 14, min: 30, sessionIdx: 2, orderType: 'TAKE_AWAY', paymentMethod: 'CASH', items: [{ sku: 'SHW0002', qty: 1 }, { sku: 'SID0004', qty: 1 }, { sku: 'DRK0006', qty: 1 }] },
      { daysAgo: 3, hour: 16, min: 0, sessionIdx: 2, orderType: 'DINE_IN', paymentMethod: 'CARD', items: [{ sku: 'SHW0007', qty: 2 }, { sku: 'SID0002', qty: 1 }, { sku: 'DRK0001', qty: 2 }, { sku: 'SAU0004', qty: 2 }], customerIdx: 9 },
      { daysAgo: 3, hour: 18, min: 0, sessionIdx: 2, orderType: 'TAKE_AWAY', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0003', qty: 2 }, { sku: 'SID0001', qty: 1 }, { sku: 'DRK0002', qty: 2 }] },
    ];

    const saleSeqPerDay: Record<string, number> = {};
    let salesCreated = 0;

    for (const sd of saleDefs) {
      const date = daysAgo(sd.daysAgo, sd.hour, sd.min);
      const dayKey = `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`;
      saleSeqPerDay[dayKey] = (saleSeqPerDay[dayKey] || 0) + 1;
      const rcptNum = receiptNumber(date, saleSeqPerDay[dayKey]);

      const existing = await prisma.sale.findUnique({ where: { receiptNumber: rcptNum } });
      if (existing) continue;

      let subtotal = 0;
      const saleItems: { productId: string; productName: string; productSku: string; quantity: number; unitPrice: number; total: number }[] = [];
      for (const item of sd.items) {
        const prod = P[item.sku];
        if (!prod) continue;
        const lineTotal = prod.sellingPrice * item.qty;
        subtotal += lineTotal;
        saleItems.push({
          productId: prod.id,
          productName: prod.name,
          productSku: prod.sku,
          quantity: item.qty,
          unitPrice: prod.sellingPrice,
          total: lineTotal,
        });
      }

      const total = subtotal;
      const session = sessions[sd.sessionIdx];

      await prisma.sale.create({
        data: {
          receiptNumber: rcptNum,
          subtotal,
          discount: 0,
          tax: 0,
          total,
          paymentMethod: sd.paymentMethod,
          paymentStatus: 'COMPLETED',
          amountPaid: total,
          change: 0,
          orderType: sd.orderType,
          kitchenStatus: 'SERVED',
          isPickedUp: true,
          sessionId: session.id,
          userId: cashierId,
          customerId: sd.customerIdx !== undefined ? customers[sd.customerIdx].id : null,
          createdAt: date,
          items: { create: saleItems },
          payments: {
            create: [{
              paymentMethod: sd.paymentMethod,
              amount: total,
              amountTendered: sd.paymentMethod === 'CASH' ? total : null,
              change: 0,
            }],
          },
        },
      });
      salesCreated++;
    }
    console.log(`✅ Sales created (${salesCreated})`);

    // ==================== Delivery Orders (8) ====================
    interface DeliveryDef {
      daysAgo: number;
      hour: number;
      customerIdx: number;
      zoneName: string;
      channel: 'PHONE' | 'ONLINE' | 'WALK_IN';
      status: 'DELIVERED' | 'PREPARING' | 'PENDING' | 'DISPATCHED' | 'READY';
      paymentMethod: PM;
      items: { sku: string; qty: number }[];
    }

    const deliveryDefs: DeliveryDef[] = [
      { daysAgo: 7, hour: 11, customerIdx: 0, zoneName: 'Osu / Labone', channel: 'PHONE', status: 'DELIVERED', paymentMethod: 'CASH', items: [{ sku: 'SHW0001', qty: 3 }, { sku: 'SID0001', qty: 2 }, { sku: 'DRK0001', qty: 3 }] },
      { daysAgo: 6, hour: 13, customerIdx: 1, zoneName: 'Osu / Labone', channel: 'ONLINE', status: 'DELIVERED', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'PLT0001', qty: 1 }, { sku: 'SID0004', qty: 1 }, { sku: 'DRK0005', qty: 1 }] },
      { daysAgo: 5, hour: 12, customerIdx: 3, zoneName: 'Tema / Spintex', channel: 'ONLINE', status: 'DELIVERED', paymentMethod: 'CARD', items: [{ sku: 'SHW0005', qty: 2 }, { sku: 'SHW0008', qty: 1 }, { sku: 'SAU0001', qty: 2 }, { sku: 'DRK0004', qty: 3 }] },
      { daysAgo: 4, hour: 18, customerIdx: 5, zoneName: 'East Legon / Airport', channel: 'PHONE', status: 'DELIVERED', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'PLT0003', qty: 1 }, { sku: 'DST0001', qty: 1 }, { sku: 'DRK0006', qty: 2 }] },
      { daysAgo: 3, hour: 19, customerIdx: 2, zoneName: 'East Legon / Airport', channel: 'ONLINE', status: 'DELIVERED', paymentMethod: 'CARD', items: [{ sku: 'SHW0007', qty: 2 }, { sku: 'SID0002', qty: 1 }, { sku: 'DRK0007', qty: 2 }] },
      { daysAgo: 1, hour: 12, customerIdx: 6, zoneName: 'Osu / Labone', channel: 'ONLINE', status: 'DISPATCHED', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0002', qty: 2 }, { sku: 'SID0001', qty: 1 }, { sku: 'DRK0001', qty: 2 }] },
      { daysAgo: 0, hour: 11, customerIdx: 8, zoneName: 'Accra Central', channel: 'PHONE', status: 'PREPARING', paymentMethod: 'CASH', items: [{ sku: 'PLT0002', qty: 1 }, { sku: 'SID0005', qty: 1 }, { sku: 'DRK0003', qty: 1 }] },
      { daysAgo: 0, hour: 10, customerIdx: 9, zoneName: 'Tema / Spintex', channel: 'ONLINE', status: 'PENDING', paymentMethod: 'MOBILE_MONEY', items: [{ sku: 'SHW0001', qty: 4 }, { sku: 'SID0001', qty: 2 }, { sku: 'SAU0001', qty: 4 }, { sku: 'DRK0004', qty: 4 }] },
    ];

    const delSeqPerDay: Record<string, number> = {};
    let deliveriesCreated = 0;

    for (const dd of deliveryDefs) {
      const date = daysAgo(dd.daysAgo, dd.hour, 0);
      const dayKey = `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`;
      delSeqPerDay[dayKey] = (delSeqPerDay[dayKey] || 0) + 1;
      const ordNum = orderNumber(date, delSeqPerDay[dayKey]);

      const existing = await prisma.deliveryOrder.findUnique({ where: { orderNumber: ordNum } });
      if (existing) continue;

      const customer = customers[dd.customerIdx];
      const zoneId = zones[dd.zoneName];
      const zone = zoneData.find(z => z.name === dd.zoneName)!;

      let subtotal = 0;
      const orderItems: { productId: string; productName: string; productSku: string; quantity: number; unitPrice: number; total: number }[] = [];
      for (const item of dd.items) {
        const prod = P[item.sku];
        if (!prod) continue;
        const lineTotal = prod.sellingPrice * item.qty;
        subtotal += lineTotal;
        orderItems.push({
          productId: prod.id,
          productName: prod.name,
          productSku: prod.sku,
          quantity: item.qty,
          unitPrice: prod.sellingPrice,
          total: lineTotal,
        });
      }

      const deliveryFee = zone.deliveryFee;
      const total = subtotal + deliveryFee;

      const confirmedAt = dd.status !== 'PENDING' ? new Date(date.getTime() + 5 * 60 * 1000) : undefined;
      const preparingAt = ['PREPARING', 'READY', 'DISPATCHED', 'DELIVERED'].includes(dd.status) ? new Date(date.getTime() + 10 * 60 * 1000) : undefined;
      const readyAt = ['READY', 'DISPATCHED', 'DELIVERED'].includes(dd.status) ? new Date(date.getTime() + 25 * 60 * 1000) : undefined;
      const dispatchedAt = ['DISPATCHED', 'DELIVERED'].includes(dd.status) ? new Date(date.getTime() + 30 * 60 * 1000) : undefined;
      const deliveredAt = dd.status === 'DELIVERED' ? new Date(date.getTime() + (zone.estimatedTime + 5) * 60 * 1000) : undefined;

      const isPaid = dd.status === 'DELIVERED';

      await prisma.deliveryOrder.create({
        data: {
          orderNumber: ordNum,
          customerId: customer.id,
          deliveryAddress: customer.address,
          deliveryZoneId: zoneId,
          channel: dd.channel,
          status: dd.status,
          confirmedAt,
          preparingAt,
          readyAt,
          dispatchedAt,
          deliveredAt,
          subtotal,
          deliveryFee,
          discount: 0,
          tax: 0,
          total,
          paymentMethod: dd.paymentMethod,
          paymentStatus: isPaid ? 'COMPLETED' : 'PENDING',
          amountPaid: isPaid ? total : 0,
          driverId: ['DISPATCHED', 'DELIVERED'].includes(dd.status) ? staffUsers['DRIVER'] : null,
          takenById: managerId,
          createdAt: date,
          items: { create: orderItems },
          statusHistory: {
            create: [
              { status: 'PENDING', changedById: managerId, changedAt: date },
              ...(confirmedAt ? [{ status: 'CONFIRMED' as const, changedById: managerId, changedAt: confirmedAt }] : []),
              ...(preparingAt ? [{ status: 'PREPARING' as const, changedById: staffUsers['KITCHEN'], changedAt: preparingAt }] : []),
              ...(readyAt ? [{ status: 'READY' as const, changedById: staffUsers['KITCHEN'], changedAt: readyAt }] : []),
              ...(dispatchedAt ? [{ status: 'DISPATCHED' as const, changedById: staffUsers['DRIVER'], changedAt: dispatchedAt }] : []),
              ...(deliveredAt ? [{ status: 'DELIVERED' as const, changedById: staffUsers['DRIVER'], changedAt: deliveredAt }] : []),
            ],
          },
        },
      });
      deliveriesCreated++;
    }
    console.log(`✅ Delivery orders created (${deliveriesCreated})`);

    // ==================== Feedback Form ====================

    // Clean up any existing feedback data for idempotency
    await prisma.feedbackOption.deleteMany({
      where: { id: { startsWith: 'sj-fbo-' } },
    });
    await prisma.feedbackQuestion.deleteMany({
      where: { id: { startsWith: 'sj-fbq-' } },
    });

    const feedbackForm = await prisma.feedbackForm.upsert({
      where: { id: 'sj-feedback-form' },
      update: {},
      create: {
        id: 'sj-feedback-form',
        title: 'How was your Shawarma?',
        description: 'Quick feedback about your order',
        status: 'ACTIVE',
      },
    });

    // Q1: How was your food?
    const sjQ1 = await prisma.feedbackQuestion.create({
      data: {
        id: 'sj-fbq-food',
        formId: feedbackForm.id,
        text: 'How was your food?',
        type: 'ICON_CARDS',
        sortOrder: 0,
        isRequired: true,
      },
    });

    // Q2: How was the service?
    const sjQ2 = await prisma.feedbackQuestion.create({
      data: {
        id: 'sj-fbq-service',
        formId: feedbackForm.id,
        text: 'How was the service?',
        type: 'ICON_CARDS',
        sortOrder: 1,
        isRequired: true,
      },
    });

    // Q1 Options
    await prisma.feedbackOption.createMany({
      data: [
        {
          id: 'sj-fbo-food-amazing',
          questionId: sjQ1.id,
          label: 'Amazing',
          iconName: 'heart',
          sortOrder: 0,
          sentiment: 'POSITIVE',
          action: 'NEXT_QUESTION',
          nextQuestionId: sjQ2.id,
        },
        {
          id: 'sj-fbo-food-good',
          questionId: sjQ1.id,
          label: 'Good',
          iconName: 'smile',
          sortOrder: 1,
          sentiment: 'POSITIVE',
          action: 'NEXT_QUESTION',
          nextQuestionId: sjQ2.id,
        },
        {
          id: 'sj-fbo-food-okay',
          questionId: sjQ1.id,
          label: 'Okay',
          iconName: 'meh',
          sortOrder: 2,
          sentiment: 'NEUTRAL',
          action: 'NEXT_QUESTION',
          nextQuestionId: sjQ2.id,
        },
        {
          id: 'sj-fbo-food-bad',
          questionId: sjQ1.id,
          label: 'Bad',
          iconName: 'frown',
          sortOrder: 3,
          sentiment: 'NEGATIVE',
          action: 'FOLLOW_UP_TEXT',
          followUpPrompt: 'Sorry to hear that! What went wrong?',
        },
      ],
    });

    // Q2 Options
    await prisma.feedbackOption.createMany({
      data: [
        {
          id: 'sj-fbo-svc-excellent',
          questionId: sjQ2.id,
          label: 'Excellent',
          iconName: 'star',
          sortOrder: 0,
          sentiment: 'POSITIVE',
          action: 'THANK_YOU',
        },
        {
          id: 'sj-fbo-svc-good',
          questionId: sjQ2.id,
          label: 'Good',
          iconName: 'thumbs-up',
          sortOrder: 1,
          sentiment: 'POSITIVE',
          action: 'THANK_YOU',
        },
        {
          id: 'sj-fbo-svc-average',
          questionId: sjQ2.id,
          label: 'Average',
          iconName: 'minus',
          sortOrder: 2,
          sentiment: 'NEUTRAL',
          action: 'THANK_YOU',
        },
        {
          id: 'sj-fbo-svc-poor',
          questionId: sjQ2.id,
          label: 'Poor',
          iconName: 'thumbs-down',
          sortOrder: 3,
          sentiment: 'NEGATIVE',
          action: 'FOLLOW_UP_TEXT',
          followUpPrompt: "We'd love to improve. What happened?",
        },
      ],
    });

    console.log('✅ Feedback form created (2 questions, 8 options)');

    // ==================== Done ====================
    console.log('\n🎉 Shawarma Joint seed completed!\n');
    console.log('Login credentials:');
    console.log('  Admin:   admin@shawarmajoint.com / shawarma123');
    console.log('  Manager: manager@shawarmajoint.com / manager123');
    console.log('  Cashier: cashier@shawarmajoint.com / cashier123');
    console.log('  Kitchen: kitchen@shawarmajoint.com / kitchen123');
    console.log('  Driver:  driver@shawarmajoint.com / driver123');
  } finally {
    await prisma.$disconnect();
    await centralPrisma.$disconnect();
  }
}

main().catch((err) => {
  console.error('❌ Seed failed:', err);
  process.exit(1);
});
