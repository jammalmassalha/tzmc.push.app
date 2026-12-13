import { CommonModule } from '@angular/common';
import { Component, OnInit, inject, signal } from '@angular/core';
import { FormControl, ReactiveFormsModule } from '@angular/forms';
import { MatButtonModule } from '@angular/material/button';
import { MatDialogModule, MatDialogRef } from '@angular/material/dialog';
import { MatFormFieldModule } from '@angular/material/form-field';
import { MatIconModule } from '@angular/material/icon';
import { MatInputModule } from '@angular/material/input';
import { MatProgressSpinnerModule } from '@angular/material/progress-spinner';
import { ChatApiService } from '../../../core/services/chat-api.service';
import { ChatStoreService } from '../../../core/services/chat-store.service';

@Component({
  selector: 'app-shuttle-shift-options-admin-dialog',
  standalone: true,
  imports: [
    CommonModule,
    ReactiveFormsModule,
    MatButtonModule,
    MatDialogModule,
    MatFormFieldModule,
    MatIconModule,
    MatInputModule,
    MatProgressSpinnerModule
  ],
  templateUrl: './shuttle-shift-options-admin-dialog.component.html',
  styleUrl: './shuttle-shift-options-admin-dialog.component.scss'
})
export class ShuttleShiftOptionsAdminDialogComponent implements OnInit {
  readonly dialogRef = inject(MatDialogRef<ShuttleShiftOptionsAdminDialogComponent>);
  private readonly api = inject(ChatApiService);
  private readonly store = inject(ChatStoreService);

  readonly times = new FormControl('', { nonNullable: true });
  readonly isLoading = signal(true);
  readonly isSaving = signal(false);
  readonly error = signal('');

  async ngOnInit(): Promise<void> {
    try {
      const { options } = await this.api.getShuttleShiftOptions();
      this.times.setValue(options.map((option) => option.label).join('\n'));
    } catch (error) {
      this.error.set(error instanceof Error ? error.message : 'טעינת שעות ההסעה נכשלה');
    } finally {
      this.isLoading.set(false);
    }
  }

  async save(): Promise<void> {
    const user = this.store.currentUser();
    if (!user) {
      this.error.set('לא נמצא משתמש מחובר');
      return;
    }
    const values = this.times.value.split(/\r?\n/).map((value) => value.trim()).filter(Boolean);
    this.isSaving.set(true);
    this.error.set('');
    try {
      await this.api.saveShuttleShiftOptions(user, values);
      this.dialogRef.close(true);
    } catch (error) {
      this.error.set(error instanceof Error ? error.message : 'שמירת שעות ההסעה נכשלה');
    } finally {
      this.isSaving.set(false);
    }
  }
}
