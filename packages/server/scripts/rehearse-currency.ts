import { rehearseCurrencyMigration } from '../src/currency-rehearsal.js';

const [file, ...extra] = process.argv.slice(2);
if (!file || extra.length) {
  console.error('请指定一份已恢复到隔离目录的个人账本副本。');
  process.exitCode = 2;
} else {
  try {
    console.log(JSON.stringify(await rehearseCurrencyMigration(file)));
  } catch (error) {
    const reason =
      error instanceof Error && error.message.startsWith('Currency rehearsal mismatch: ')
        ? error.message
        : '请核对个人账本副本、迁移版本、数据完整性和金额范围。';
    console.error('多币种迁移演练失败。' + reason);
    process.exitCode = 1;
  }
}
