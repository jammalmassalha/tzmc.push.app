import { Injectable } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { Observable } from 'rxjs';
import { map, catchError } from 'rxjs/operators';
import { of } from 'rxjs';
import { runtimeConfig } from '../config/runtime-config';
import { LoggerService } from './logger.service';

/**
 * Request model for sending a notification
 */
export interface SendNotificationRequest {
  targetUser: string;
  title?: string;
  shortText?: string;
  longText?: string;
  senderuser?: string;
  imageUrl?: string;
}

/**
 * Details about which devices received the notification
 */
export interface NotificationDetails {
  sentTo: string[];
  failedDevices: string[];
}

/**
 * Response model from the notification send endpoint
 */
export interface SendNotificationResponse {
  status: string;
  details?: NotificationDetails;
  error?: string;
}

/**
 * Service for sending notifications via the /notify endpoint
 *
 * Usage:
 * ```typescript
 * constructor(private notificationService: NotificationSendService) {}
 *
 * sendAlert() {
 *   this.notificationService.send({
 *     targetUser: 'john.doe',
 *     shortText: 'You have a new message',
 *     title: 'New Message'
 *   }).subscribe({
 *     next: (response) => console.log('Sent:', response),
 *     error: (error) => console.error('Error:', error)
 *   });
 * }
 * ```
 */
@Injectable({
  providedIn: 'root'
})
export class NotificationSendService {
  private readonly notifyUrl = `${runtimeConfig.notifyReplyUrl.replace('/reply', '')}/notify`;
  private readonly logger = new LoggerService('NotificationSendService');

  constructor(private http: HttpClient) {}

  /**
   * Send a notification to a specific user
   *
   * @param request - The notification request with targetUser and optional fields
   * @returns Observable with the send response
   *
   * Example:
   * ```typescript
   * this.notificationService.send({
   *   targetUser: 'user@tzmc',
   *   shortText: 'New order received',
   *   title: 'Alert',
   *   senderuser: 'OrderSystem'
   * }).subscribe(response => console.log(response));
   * ```
   */
  send(request: SendNotificationRequest): Observable<SendNotificationResponse> {
    if (!request.targetUser || request.targetUser.trim() === '') {
      const error = 'targetUser is required and cannot be empty';
      this.logger.error('[NOTIFY] ' + error);
      return of({
        status: 'error',
        error: error
      } as SendNotificationResponse);
    }

    const payload: SendNotificationRequest = {
      targetUser: request.targetUser.trim(),
      ...(request.title && { title: request.title.trim() }),
      ...(request.shortText && { shortText: request.shortText.trim() }),
      ...(request.longText && { longText: request.longText.trim() }),
      ...(request.senderuser && { senderuser: request.senderuser.trim() }),
      ...(request.imageUrl && { imageUrl: request.imageUrl.trim() })
    };

    this.logger.info(`[NOTIFY] Sending notification to ${request.targetUser}`);

    return this.http.post<SendNotificationResponse>(this.notifyUrl, payload).pipe(
      map(response => {
        if (response.status === 'done' && !response.error) {
          this.logger.info(
            `[NOTIFY] Successfully sent to ${response.details?.sentTo.length ?? 0} devices`
          );
        } else {
          this.logger.warn(`[NOTIFY] Send failed: ${response.error}`);
        }
        return response;
      }),
      catchError(error => {
        this.logger.error(`[NOTIFY] Error: ${error.message || error}`);
        return of({
          status: 'error',
          error: `Network error: ${error.message || error}`
        } as SendNotificationResponse);
      })
    );
  }

  /**
   * Send a simple notification with just a message
   *
   * @param targetUser - The user to send to
   * @param message - The message text
   * @param title - Optional title
   * @param senderUser - Optional sender name
   * @returns Observable with the send response
   *
   * Example:
   * ```typescript
   * this.notificationService.sendSimple(
   *   'john.doe',
   *   'You have a new order',
   *   'New Order'
   * ).subscribe(response => console.log(response));
   * ```
   */
  sendSimple(
    targetUser: string,
    message: string,
    title?: string,
    senderUser?: string
  ): Observable<SendNotificationResponse> {
    return this.send({
      targetUser,
      shortText: message,
      longText: message,
      title,
      senderuser: senderUser
    });
  }

  /**
   * Send a notification with an image
   *
   * @param targetUser - The user to send to
   * @param imageUrl - URL of the image to attach
   * @param shortText - Short message text
   * @param title - Optional title
   * @param longText - Optional long message text
   * @param senderUser - Optional sender name
   * @returns Observable with the send response
   *
   * Example:
   * ```typescript
   * this.notificationService.sendWithImage(
   *   'john.doe',
   *   'https://example.com/image.jpg',
   *   'New document uploaded',
   *   'Document Alert'
   * ).subscribe(response => console.log(response));
   * ```
   */
  sendWithImage(
    targetUser: string,
    imageUrl: string,
    shortText?: string,
    title?: string,
    longText?: string,
    senderUser?: string
  ): Observable<SendNotificationResponse> {
    return this.send({
      targetUser,
      imageUrl,
      shortText,
      longText,
      title,
      senderuser: senderUser
    });
  }

  /**
   * Send a notification to multiple users
   *
   * @param targetUsers - Array of users to send to
   * @param message - The message to send
   * @param title - Optional title
   * @param senderUser - Optional sender name
   * @returns Observable[] - Array of observables for each user
   *
   * Example:
   * ```typescript
   * const users = ['user1', 'user2', 'user3'];
   * forkJoin(
   *   this.notificationService.sendToMultiple(
   *     users,
   *     'Important announcement',
   *     'System Alert'
   *   )
   * ).subscribe(responses => console.log(responses));
   * ```
   */
  sendToMultiple(
    targetUsers: string[],
    message: string,
    title?: string,
    senderUser?: string
  ): Observable<SendNotificationResponse>[] {
    return targetUsers.map(user =>
      this.sendSimple(user, message, title, senderUser)
    );
  }
}
