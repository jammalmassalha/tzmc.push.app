"use strict";
/**
 * Phone Number Security Utility
 *
 * Provides secure handling of phone numbers:
 * - Hashing for storage and comparison
 * - Masking for display in UI/API responses
 * - Validation and normalization
 *
 * Implementation approach:
 * 1. Store only hashed phone numbers in main database
 * 2. Display masked numbers in API responses
 * 3. Use encryption vault for actual phone numbers (separate secure storage)
 * 4. Log all access to real phone numbers
 */
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.PhoneSecurityService = exports.PHONE_SECURITY_CONFIG = void 0;
exports.formatPhoneForAPI = formatPhoneForAPI;
exports.logPhoneAccess = logPhoneAccess;
const crypto_1 = __importDefault(require("crypto"));
/**
 * Configuration for phone number security
 */
exports.PHONE_SECURITY_CONFIG = {
    // Salt for hashing - MUST be kept secret and never hardcoded in production
    // Use from environment variable
    PHONE_HASH_SALT: process.env.PHONE_HASH_SALT || 'default-salt-change-in-production',
    // Algorithm for hashing
    HASH_ALGORITHM: 'sha256',
    // Whether to encrypt phone numbers at rest
    ENCRYPT_AT_REST: process.env.PHONE_ENCRYPT_AT_REST === 'true',
    // Encryption key for phone numbers (should be in AWS KMS or similar)
    ENCRYPTION_KEY: process.env.PHONE_ENCRYPTION_KEY || '',
};
/**
 * Utility class for secure phone number handling
 */
class PhoneSecurityService {
    /**
     * Hash a phone number for storage in database
     *
     * Returns the same hash every time for the same phone number
     * (allows for secure comparison without storing real number)
     *
     * @param phoneNumber - The actual phone number to hash
     * @returns SHA256 hash of the phone number
     */
    static hashPhoneNumber(phoneNumber) {
        if (!phoneNumber || typeof phoneNumber !== 'string') {
            return '';
        }
        const normalized = phoneNumber.trim().replace(/\D/g, '');
        if (!normalized) {
            return '';
        }
        return crypto_1.default
            .createHash(exports.PHONE_SECURITY_CONFIG.HASH_ALGORITHM)
            .update(normalized + exports.PHONE_SECURITY_CONFIG.PHONE_HASH_SALT)
            .digest('hex');
    }
    /**
     * Verify a phone number against its hash
     *
     * Safe for comparing without revealing the actual number
     *
     * @param phoneNumber - The phone number to verify
     * @param hash - The previously stored hash
     * @returns true if phone number matches the hash
     */
    static verifyPhoneNumber(phoneNumber, hash) {
        if (!phoneNumber || !hash) {
            return false;
        }
        const computedHash = this.hashPhoneNumber(phoneNumber);
        return computedHash === hash;
    }
    /**
     * Mask a phone number for display in UI/API responses
     *
     * Example: "050-123-4567" becomes "050-***-4567"
     *
     * @param phoneNumber - The phone number to mask
     * @returns MaskedPhone object with display and hash
     */
    static maskPhoneNumber(phoneNumber) {
        if (!phoneNumber || typeof phoneNumber !== 'string') {
            return {
                display: '***-***-****',
                hash: '',
                exists: false,
            };
        }
        const normalized = phoneNumber.trim();
        // Different masking patterns based on length
        let masked;
        if (normalized.length >= 10) {
            // Israeli format: 050-123-4567 -> 050-***-4567
            masked = normalized.substring(0, 3) + '-***-' + normalized.substring(normalized.length - 4);
        }
        else if (normalized.length >= 7) {
            // Short format: 123-4567 -> ***-4567
            masked = '***-' + normalized.substring(normalized.length - 4);
        }
        else {
            // Very short: show nothing
            masked = '***-***';
        }
        return {
            display: masked,
            hash: this.hashPhoneNumber(phoneNumber),
            exists: true,
        };
    }
    /**
     * Normalize phone number to standard format
     *
     * Handles:
     * - Removing spaces, dashes, parentheses
     * - Adding leading 0 for Israeli numbers
     * - Validating length
     *
     * @param phoneNumber - Raw phone number input
     * @returns Normalized phone number or empty string if invalid
     */
    static normalizePhoneNumber(phoneNumber) {
        if (!phoneNumber || typeof phoneNumber !== 'string') {
            return '';
        }
        // Remove common formatting characters
        let normalized = phoneNumber
            .trim()
            .replace(/[\s\-()\.]/g, '')
            .replace(/^\+?972/, '0'); // Convert +972 country code to 0
        // Validate it's all digits
        if (!/^\d+$/.test(normalized)) {
            return '';
        }
        // Israeli phone numbers are typically 10 digits (05X-XXX-XXXX)
        if (normalized.length === 10 && normalized.startsWith('0')) {
            return normalized;
        }
        // Also accept 9 digit without leading 0
        if (normalized.length === 9 && !normalized.startsWith('0')) {
            return '0' + normalized;
        }
        // For other lengths, just return as-is if numeric
        return normalized;
    }
    /**
     * Check if phone number looks valid
     *
     * @param phoneNumber - Phone number to validate
     * @returns true if appears to be a valid phone format
     */
    static isValidPhoneNumber(phoneNumber) {
        const normalized = this.normalizePhoneNumber(phoneNumber);
        // Israeli phone: 10 digits starting with 0, or international format
        return /^0[234589]\d{8}$/.test(normalized) || /^\+\d{10,}$/.test(phoneNumber);
    }
    /**
     * Encrypt phone number for storage in secure vault
     *
     * Use this for phones that need to be retrievable later
     * Store in separate encrypted database/vault
     *
     * @param phoneNumber - Phone to encrypt
     * @returns Encrypted phone number (or phone itself if encryption disabled)
     */
    static encryptPhoneNumber(phoneNumber) {
        if (!exports.PHONE_SECURITY_CONFIG.ENCRYPT_AT_REST || !exports.PHONE_SECURITY_CONFIG.ENCRYPTION_KEY) {
            // If encryption not configured, return empty
            return '';
        }
        try {
            const iv = crypto_1.default.randomBytes(16);
            const cipher = crypto_1.default.createCipheriv('aes-256-cbc', Buffer.from(exports.PHONE_SECURITY_CONFIG.ENCRYPTION_KEY, 'hex'), iv);
            let encrypted = cipher.update(phoneNumber, 'utf8', 'hex');
            encrypted += cipher.final('hex');
            // Return IV + encrypted data (needed for decryption)
            return iv.toString('hex') + ':' + encrypted;
        }
        catch (error) {
            console.error('[PHONE-SECURITY] Encryption failed:', error);
            return '';
        }
    }
    /**
     * Decrypt phone number from secure vault
     *
     * @param encryptedPhone - Previously encrypted phone number
     * @returns Decrypted phone number or empty string if decryption fails
     */
    static decryptPhoneNumber(encryptedPhone) {
        if (!exports.PHONE_SECURITY_CONFIG.ENCRYPT_AT_REST || !exports.PHONE_SECURITY_CONFIG.ENCRYPTION_KEY) {
            return '';
        }
        try {
            const parts = encryptedPhone.split(':');
            if (parts.length !== 2) {
                return '';
            }
            const iv = Buffer.from(parts[0], 'hex');
            const decipher = crypto_1.default.createDecipheriv('aes-256-cbc', Buffer.from(exports.PHONE_SECURITY_CONFIG.ENCRYPTION_KEY, 'hex'), iv);
            let decrypted = decipher.update(parts[1], 'hex', 'utf8');
            decrypted += decipher.final('utf8');
            return decrypted;
        }
        catch (error) {
            console.error('[PHONE-SECURITY] Decryption failed:', error);
            return '';
        }
    }
}
exports.PhoneSecurityService = PhoneSecurityService;
/**
 * Convert a database phone field to API response format
 *
 * @param phoneFromDb - Phone number from database
 * @returns PhoneNumberResponse safe for API
 */
function formatPhoneForAPI(phoneFromDb) {
    if (!phoneFromDb) {
        return {
            masked: '',
            hash: '',
            hasPhone: false,
        };
    }
    const masked = PhoneSecurityService.maskPhoneNumber(phoneFromDb);
    return {
        masked: masked.display,
        hash: masked.hash,
        hasPhone: true,
    };
}
/**
 * Example middleware for logging phone number access
 *
 * Add to any handler that accesses real phone numbers
 */
function logPhoneAccess(userId, action, phoneNumber) {
    const timestamp = new Date().toISOString();
    const masked = phoneNumber ? PhoneSecurityService.maskPhoneNumber(phoneNumber).display : '(none)';
    console.log(`[PHONE-ACCESS] timestamp=${timestamp} action=${action} user=${userId} phone=${masked}`);
    // TODO: Send to audit log service
    // auditLogService.log({
    //   action: 'PHONE_NUMBER_ACCESS',
    //   details: { userId, action, maskedPhone: masked },
    //   timestamp
    // });
}
