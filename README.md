# UniBridge

**Connect. Belong. Succeed.**

UniBridge is a full-stack student connection platform for all new college students and transfer students who face problems when coming to a new university. Arriving somewhere unfamiliar is hard: you do not know anyone in your classes, you are not sure how things work, and asking for help feels awkward. Students can create a detailed profile, highlight their courses and interests, discover compatible classmates, send connection requests, save profiles they want to revisit, and build smaller communities around shared goals.

The platform also supports practical campus-life workflows: students can browse events, join activities, request an event buddy, create or join small buddy groups, and chat with group members before meeting in person. UniBridge includes helpful guides, a dashboard question assistant for general university-life questions, and a communication helper that drafts respectful messages for professors, classmates, advisors, and campus offices.

Live site: [https://uni-bridge-nu.vercel.app](https://uni-bridge-nu.vercel.app)

## Screenshots

### Landing

<img width="1511" height="835" alt="Screenshot 2026-12-02 at 12 07 58" src="https://github.com/user-attachments/assets/22459cd5-368b-45d2-ae89-c985012a0ac4" /> 

### Dashboard

<img width="1512" height="835" alt="Screenshot 2026-12-02 at 12 08 38" src="https://github.com/user-attachments/assets/d73fb77e-680f-441c-80c6-600a06558fac" />


### Discover

<img width="1512" height="834" alt="Screenshot 2026-12-02 at 12 09 28" src="https://github.com/user-attachments/assets/205ff21f-1d38-4ebe-a586-aa78920d0d78" />


### Events

<img width="1512" height="836" alt="Screenshot 2026-12-02 at 12 09 47" src="https://github.com/user-attachments/assets/cb26e8ad-6d62-4340-93d3-5d22025abbde" />


## Features

- University email account creation and sign-in
- Student profile setup with name, university, major, year, country, languages, courses, interests, bio, and profile photo
- Profile completion tracking
- Student discovery with transparent compatibility scores
- Connection requests with sent, pending, accepted, declined, and removed states
- Saved profiles in the Connections page
- Campus events with join and buddy-request actions
- Event buddy groups with create, join, leave, delete, member lists, preferences, and group conversation
- Email confirmation on signup, then a persistent session so you sign in once
- In-app notifications for connection requests and buddy-group messages
- Dashboard chatbot for general university and campus-life questions
- Communication helper for drafting polished university messages
- AI routes require a signed-in session and allow 15 requests per minute per user
- Practical guides for common situations new and transfer students run into
- Production-backed Supabase data for users, profiles, requests, events, groups, and messages

## Tech Stack

- Next.js App Router
- TypeScript
- Tailwind CSS
- Supabase Auth and PostgreSQL
- Groq API through server routes
- Zod validation
- Lucide React icons
- Vitest
- Vercel

## Project Structure

```bash
app/                 Next.js routes and pages
components/          Reusable UI and feature components
lib/                 Data access, validation, matching, and Supabase helpers
supabase/            Database schema, seed, messaging, notifications, and migrations
docs/                Backend review notes and README screenshots
```

## Environment Variables

Create `.env.local` from `.env.example` and add:

```bash
NEXT_PUBLIC_SUPABASE_URL=
NEXT_PUBLIC_SUPABASE_ANON_KEY=
SUPABASE_SERVICE_ROLE_KEY=
GROQ_API_KEY=
NEXT_PUBLIC_APP_URL=http://localhost:3000
```

For Vercel, add the same variables in **Project Settings → Environment Variables**. Use the live domain for production:

```bash
NEXT_PUBLIC_APP_URL=https://uni-bridge-nu.vercel.app
```

Do not commit real keys.

## Local Setup

```bash
npm install
npm run dev
```

Open:

```bash
http://localhost:3000
```

## Supabase Setup

Run these files in the Supabase SQL Editor in this order. Each one is additive
and safe to re-run, apart from `reset.sql`.

| # | File | What it does |
| --- | --- | --- |
| 1 | `supabase/reset.sql` | Drops existing tables. **Only run this when you are happy to delete test data.** |
| 2 | `supabase/schema.sql` | Core tables, row-level security, and the profile trigger |
| 3 | `supabase/seed.sql` | Universities, interests, and the course catalogue |
| 4 | `supabase/messaging.sql` | Direct messages between accepted connections |
| 5 | `supabase/notifications.sql` | Notifications table and the new-message trigger |
| 6 | `supabase/group-messages.sql` | Buddy-group conversations and their notification trigger |
| 7 | `supabase/profile-courses.sql` | Adds `profiles.courses`, without which courses do not save |
| 8 | `supabase/backend-fixes.sql` | Foreign-key indexes and tighter RLS on requests, connections, and messages |

Two situational files:

- `supabase/profile-auto-create.sql` — run if your project already has users in
  Authentication. It backfills missing profile rows and installs the signup
  trigger that keeps new users visible in Discover.
- `supabase/discover-visibility-fix.sql` — run if real users exist but Discover
  is blank. It refreshes the profile visibility rule.

### Email confirmation

Signup expects confirmation to be on. In Supabase, go to
**Authentication → Providers → Email** and enable **Confirm email**. With it off,
accounts are confirmed instantly and the confirmation step is skipped.

In Supabase Authentication URL settings, add:

```bash
https://uni-bridge-nu.vercel.app/**
http://localhost:3000/**
```

## Useful Commands

```bash
npm run dev
npm run build
npm run lint
npm run typecheck
npm test
```

## Deployment

1. Push the latest code to GitHub.
2. Import the GitHub repository in Vercel.
3. Add the environment variables in Vercel.
4. Run the Supabase SQL files.
5. Deploy from Vercel.
6. Confirm the live site opens at [https://uni-bridge-nu.vercel.app](https://uni-bridge-nu.vercel.app).

## Safety Notes

UniBridge is designed around safer student connections. Students should meet in public campus spaces, avoid sharing sensitive personal or financial information, report suspicious behavior, and confirm official university policies with the correct university office.

Sample Stony Brook content is included for launch testing and should not be presented as official university policy.
