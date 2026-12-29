# LedgerFlow manual and tutorial

This manual is for the staff of Manrique and Associates. New to LedgerFlow? Do the tutorial first, then use the other sections when you need them.

## How LedgerFlow is laid out

Everything depends on the **Scope** list at the top right. Pick a client there and you work inside that client. Pick no client and you see the whole firm.

![The firm dashboard, with the menu on the left and the Scope list at the top](m00-dashboard.webp)

The menu on the left has four parts:

| Menu part | What you do there |
| --- | --- |
| Main | Dashboard, Message Center, Calendar |
| The client’s name (shows after you pick a client) | That client’s own books, bank accounts, documents and customers |
| Firm Work | Reports, Payroll, Tax Returns, Document Queue, Time Tracking |
| Firm Settings | Firm Profile, staff, the firm’s own invoices, services and expenses, and the Clients list |

The firm’s own books are separate from every client’s books. **Invoices (Firm)** is what you bill your clients. **Sales (Invoices)** is what a client bills their customers.

The staff side is navy and cream. The client portal is white and green. On a phone, tap **☰** to open the menu.

## Tutorial: your first practice run

You will create a pretend client, record one sale and one expense, match them to the bank, and print a report. The report should show a **$380.00 profit**. Do this as an administrator, because only administrators can mark and remove practice clients.

In the pictures, the orange boxes show what to press or fill in, in number order. The names in them are made up.

### Step 1. Sign in

1. Go to portal.manriqueassociates.com.
2. Choose **Staff**, type your email and password, and press **Sign in**.
3. Type the 6-digit code from your authenticator app and press **Verify**. The first time, you scan a QR code with Google Authenticator or Authy instead, then press **Verify & activate**.

![Sign-in page: choose Staff, then Sign in](m01-sign-in.webp)

### Step 2. Create the practice client

1. Open **Firm Settings → Clients** and press **+ Add Client**.
2. Name: Practice Bakery. Entity type: LLC. Industry: Restaurant / Food Service. Email: practice@example.com. Choose any region.
3. Under Services, tick **Bookkeeping**.
4. Under Portal Access, **untick** “Create client portal login and send welcome email”. It starts ticked.
5. Press **Create Client & Assign Tasks**.
6. **Refresh the page.** Until you do, the new client’s menu is incomplete.
7. Open **Clients** again and press **View** next to Practice Bakery. Scroll down and tick **This is a test client (sample data)**.
8. Press **Open Workspace**. The Scope list should now say Practice Bakery.

Item 1, the Clients page:

![Clients page with the Add Client button](m02-clients.webp)

Item 2, the client’s information:

![New client form filled in for Practice Bakery](m03-new-client.webp)

Items 3 to 5, services and portal access:

![Bookkeeping ticked, portal login unticked, and the Create Client button](m04-services.webp)

Items 7 and 8, marking it as a test client:

![The test client box and the Open Workspace button](m05-test-client.webp)

### Step 3. Add a bank account

1. In the menu, open **Bank and Credit Cards** and press **+ Add account**.
2. Type: Bank account. Name: Practice Checking. Press **Add account**.

![Bank and Credit Cards page with the Add account button](m06-bank.webp)

### Step 4. Record a sale

1. Open **Sales (Invoices)** and press **+ New Invoice**.
2. Under Customer, choose **Add a new customer** and type Sunset Events.
3. Set Status to **Sent** and the invoice date to 12/26/2026.
4. Add one line: Catering, quantity 1, price 500. Leave the tax at 0. Press **Save Invoice**.
5. LedgerFlow may move you to a page called Invoices. Open **Sales (Invoices)** again from the menu.
6. Press the green check (✅) on the invoice row.
7. Under “Deposited to”, choose Practice Checking, then press **Mark as paid**.

Items 2 to 4, the invoice:

![New invoice for Sunset Events, 500 dollars, status Sent](m07-invoice.webp)

Items 5 and 6, the green check:

![Sales (Invoices) page with the green check on the invoice row](m08-paid.webp)

Item 7, where the money went:

![Deposited to Practice Checking, then Mark as paid](m09-deposited-to.webp)

Use the ✅ here, not the **✓ Paid** button on the Invoices page. That one does not ask where the money went, so the bank line would not find its match.

### Step 5. Record an expense

1. Open **Expenses – Bills** and press + Add Expense or + Log Expense.
2. Date: 12/26/2026. Amount: 120. Vendor name: Restaurant Depot. Choose a category from the list.
3. Leave “Bill due date” empty, because this one is already paid. Press **Save Expense**.

![Expense form: amount, vendor name, category and Save Expense](m10-expense.webp)

### Step 6. Import the bank statement and match it

1. Save the practice file **practice-statement.csv** with the **Download** button at the end of this tutorial.
2. Open **Bank and Credit Cards** and press **Import statement** under Practice Checking.
3. Choose the file, check the preview, and press **Import**. The account opens by itself with two lines, +500.00 and –120.00.
4. Press **Match all obvious (2)**, or **Match** on each line.

Item 2, the import button:

![Import statement button under Practice Checking](m11-import-button.webp)

Item 3, the preview:

![Preview of the two practice lines and the Import button](m12-import.webp)

Item 4, matching:

![Two lines to review and the Match all obvious button](m13-match.webp)

### Step 7. Reconcile

1. On the same screen, press **Reconcile…**.
2. Statement date: 12/26/2026. Beginning balance: 0. Ending balance: 380.
3. When the difference is $0.00, press **Sign off**. The lines now show 🔒 Reconciled.

![Reconcile window with a difference of 0.00 and the Sign off button](m14-reconcile.webp)

### Step 8. Run the report

1. Open **Firm Work → Reports**. Choose Practice Bakery.
2. Set the period from 12/01/2026 to 12/31/2026.
3. Press **Profit & Loss**. You should see $500.00 income, $120.00 expenses and **$380.00 net income**.
4. Press **Print / Save PDF** to get a copy with the firm’s letterhead.

![Profit and Loss report showing net income of 380 dollars](m15-profit-loss.webp)

### Step 9. Remove the practice client

1. Open **Firm Settings → Clients** and press **Clean up test clients**.
2. **Read the list first.** It deletes every client marked as a test, not only Practice Bakery, and it cannot be undone.
3. If Practice Bakery is the only name, type DELETE and confirm.

![Clean up test clients button on the Clients page](m16-clean-up.webp)

The practice file:

```csv
Date,Description,Amount
12/26/2026,Deposit Sunset Events,500.00
12/26/2026,Restaurant Depot,-120.00
```

## Set up the firm

Do these once, under **Firm Settings**. Firm Profile, Staff & Access and Checklist Templates are for administrators only.

1. **Firm Profile.** Upload your logo and fill in your address, phone and payment methods. Turn on “On invoice” for each item clients should see.
2. **Services (Firm).** Press **+ Add Service** for each thing you sell, with its usual price. These fill in your invoices. A price change affects new invoices only.
3. **Staff & Access.** Press **+ Add Staff Member** and enter the name, email and role. They set up their authenticator app at first sign-in.
4. **Manage Regions** (inside Staff & Access). Give each staff member their regions. Without one, their Clients list is empty.
5. **Checklist Templates.** Edit the list of documents that new tax clients are asked for.

## Clients

The one client list is **Firm Settings → Clients**.

### Add a client

1. Press **+ Add Client** and fill in the name, entity type, email and region.
2. For a business, pick the industry. This loads a ready-made Chart of Accounts.
3. Choose the services: Tax Returns, Bookkeeping, Payroll, RouteWorth.
4. Untick any starting tasks you don’t need.
5. Leave “Create client portal login” ticked if they should have access now. Press **Create Client & Assign Tasks**.

### Give an existing client access

1. Open **Clients** and press **View** on the client.
2. Under Client Portal Access, check the email and press **Create Login**. For now, only the owner’s account can do this.
3. Write to the client yourself. Tell them to go to portal.manriqueassociates.com, choose **Client**, type their email and press **Send Code**. They type the code from their email and never need a password.

LedgerFlow also sends a welcome email with these steps, about 5 minutes later. While emails are in test mode, that email goes to the owner instead of the client.

## A business client’s books

Pick the client in Scope first. LedgerFlow then writes the journal entry for each sale, expense, bill and deposit by itself.

| What happened | Where to record it |
| --- | --- |
| The client billed a customer | **Sales (Invoices)** → + New Invoice, status Sent |
| The customer paid that invoice | Press ✅ on the invoice and choose where the money went |
| Money came in with no invoice | **Transactions** → + Income |
| Something was bought and paid for | **Expenses – Bills**, with no due date |
| A bill arrived but is not paid yet | **Bill Tracker** → + Enter Bill, with a due date |
| That bill was paid | **Bill Tracker** → Mark paid |
| There is a paper receipt | **Expenses – Bills** → Snap a receipt, then type the amount |
| The client wants to give a price first | **Sales (Invoices)** → Estimates, then Make invoice once accepted |

**Record each sale only once.** If it has an invoice, mark the invoice paid and do not also add it as income, or it counts twice.

### Cash and checks

1. When a customer pays by cash or check, choose **not yet deposited**.
2. After the trip to the bank, open **Transactions → Record a deposit**.
3. Tick the payments that were in that deposit. If a card company kept a fee, type it in.
4. Press **Save deposit**. The total should equal the one line on the bank statement.

### Other lists

- **Items and Inventory:** products and services with prices. Stock goes down when an invoice is sent.
- **Taxes:** sales tax collected and paid for each location. It keeps track only and does not file the return.
- **Employees:** basic information. Only staff can set pay and W-4 details.

### Payroll

Open **Firm Work → Payroll → Pay Runs → Run Payroll**. Federal withholding uses the IRS 2026 or 2027 tables, chosen by the pay date. LedgerFlow does not calculate state tax or stop Social Security at the yearly limit, so enter those by hand.

## Bank statements and reconciling

Reconciling proves the books agree with the bank. Do it for every bank account and credit card, every month.

1. On the bank’s website, download the month’s transactions as a **CSV** file. PDF statements cannot be read.
2. In LedgerFlow, open **Bank and Credit Cards → Import statement**. Importing the same lines twice is safe because repeats are skipped.
3. Press **Open** on the account and go through each line under **To review**:
   - **Match:** LedgerFlow found the record.
   - **Choose…:** several records fit, so pick the right one.
   - **+ Add income** or **+ Add expense:** nothing was recorded yet.
   - **Ignore:** transfers between the client’s own accounts, and credit card payments.
4. Press **Reconcile…** and enter the statement date and ending balance. The first time, you also type the beginning balance.
5. When the difference is exactly $0.00, press **Sign off**. The lines are then locked.

To fix something after signing, press **Reopen last**. Use this screen rather than the older **Ledger Bank Import**, because using both can count the same activity twice.

## Month-end close

The Dashboard tells you what each bookkeeping client still needs. Clear the Scope list so no client is selected, then look at **Month-end close**. Each close is due on the 10th of the next month.

1. **Waiting for statements:** import the month’s bank file.
2. **Review transactions:** match the remaining bank lines and check expenses the client entered.
3. **Reconcile accounts:** sign off every bank account and card through the end of the month.
4. **Final review:** read the Profit & Loss and Balance Sheet, then press **Mark closed**.

A client moves to the next step by itself when the work is done.

## Individual tax clients

Pick the client in Scope and open **Overview**. Most of the work starts there.

1. **Engagement letters → + Send letter.** Check the preview and send. The client signs in their portal by typing their name.
2. **The client uploads documents** from their checklist, or marks “I don’t have this”.
3. **Firm Work → Document Queue.** Open each file, then press **Mark reviewed**.
4. **Firm Work → Tax Returns → + New Return.** Keep the status up to date, because the client sees it.
5. **Final tax summary → + Send summary.** Enter the refund or balance due for each return. The client can view and print it.

The amounts in the summary are typed by you, so compare them with the filed return before sending. Never type a Social Security number or a full bank account number. Use the last 4 digits only.

## Billing your clients

The firm’s own billing is under **Firm Settings → Invoices (Firm)**.

- **One invoice:** press **+ Add Firm Charge**, choose the client, add the services, and save.
- **The same amount every month:** press **Monthly billing → + New monthly charge**. LedgerFlow creates each invoice on the day you choose. You still email it yourself.
- **Send it:** press **Email** on the invoice. The client gets the invoice with a PDF attached.
- **Record the payment:** mark the invoice paid when a Zelle, check or cash payment arrives.

### Bill for your time

1. Open **Firm Work → Time Tracking**. Press **Start** for a timer, or **+ Add Time** to type the hours.
2. Under **Ready to bill**, press **Create firm charge** next to the client.
3. Email it from **Invoices (Firm)**.

## Reports

Open **Firm Work → Reports**. Choose the client, then the period, then the report. Only staff can see this page.

| Report | The question it answers |
| --- | --- |
| Profit & Loss | Did the business make money? |
| Balance Sheet | What does it own and owe? |
| Trial Balance | Do debits equal credits, account by account? |
| Cash Flow | What money came in and went out each month? |
| CFO Dashboard | How is the business doing overall, on one page? |
| Books Check | Is every record in the ledger, and does it agree with the bank? |

Individual clients have Income Summary, Expense Summary, Documents and Tax Checklist instead.

### Before you trust a client’s Balance Sheet

LedgerFlow only posts records entered since December 25, 2026, or since the client was added if that is later. For an existing client, do this once in **Books Check**:

1. Press **Enter opening balances** and copy the balances from the last bank statement and prior books. You can do this only once per client, so check the numbers first.
2. If older records should count too, an administrator presses **Post older records**, then **Preview**, then **Post these entries**.
3. Open anything listed as not in the ledger and save it again.

## Messages, calendar and team notes

- **Message Center:** messages between the firm and the client. The client sees everything here.
- **Team notes** (on the client’s Overview): private notes for staff. The client never sees them.
- **Calendar:** bills, money to collect, tasks, firm invoices, month-end closes and staff birthdays. Tax filing deadlines are not added automatically, so create a task for each one.

## What clients see

Clients see only their own information and cannot run the firm’s reports.

|  | Business client | Individual client |
| --- | --- | --- |
| First screen | Home, with shortcuts for bills, invoices and customers | Home, with next steps for the tax year |
| Can do | Enter invoices, expenses, bills, deposits and time. Import bank statements and match lines | Upload documents, confirm their details, sign the engagement letter |
| Can see | Dashboard charts, who owes them, their reconciled status | Return status, tax summary, prior returns |
| Can pay you | Dashboard → Firm billing | Home → Invoices from the firm |
| Cannot do | Sign off a reconciliation, set employee pay, change an expense you already approved | See any bookkeeping screens |

## Not live yet

As of December 26, 2026, these are still being tested or not built. Don’t promise them to clients.

| Feature | Where it stands |
| --- | --- |
| Emails to clients | Test mode. Every invoice, reminder and alert goes to the owner, not to the client. Sign-in codes are separate |
| Online card payments | Work with test cards only. No real money moves yet |
| Spanish client portal | Built, but hidden until it is approved |
| Automatic bank connection | Not built. Import CSV files |
| Team chat between staff | Not built. Use Team notes |
| Journal entries for card payments, transfers and sales tax payments | Not automatic. Enter them by hand in **Journal Entries** |

## Fixing common problems

| Problem | What to do |
| --- | --- |
| “Please select a client first” | Pick a client in the Scope list at the top |
| A menu item is missing | Check that a business client is selected. Individual clients have a shorter menu |
| A staff member sees no clients | Give them a region in Staff & Access |
| “Invalid code” at sign-in | Wait for the next code in the authenticator app and type it right away |
| A client says no account was found | Check the spelling of the email, then check they have portal access |
| The bank file will not import | Download it again as CSV, not PDF |
| Sign off is not possible | Match or ignore every line up to the date, then check both balances |
| A payment cannot be changed | It is part of a deposit or matched to the bank. Undo or unmatch that first |
| An expense is not in the reports | Run **Books Check**, open the expense from the list and save it again |
| A client did not get an email | Emails are in test mode. See Not live yet |

Questions? Call the office at 786-461-5931.
